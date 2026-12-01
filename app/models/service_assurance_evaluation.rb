# frozen_string_literal: true

class ServiceAssuranceEvaluation < ActiveRecord::Base
  belongs_to :assurance_case, class_name: 'ServiceAssuranceCase', foreign_key: 'case_id'

  validates :case_id, presence: true, uniqueness: true

  # Motivos de catálogo (atributos virtuales del formulario; se combinan en
  # conciliation_notes como "[CODIGO] observaciones"). Sin migraciones.
  attr_accessor :noaplica_reason, :rejection_reason

  # Extrae [código, texto] de notas con formato "[CODIGO] resto".
  # Histórico de texto libre: código nil, texto íntegro.
  def catalog_entry
    m = conciliation_notes.to_s.strip.match(/\A\[([A-Z0-9_]+)\]\s*(.*)\z/m)
    m ? [m[1], m[2].to_s.strip] : [nil, conciliation_notes.to_s.strip]
  end

  def catalog_code
    catalog_entry[0]
  end

  def catalog_text
    catalog_entry[1]
  end

  # Clasificación operativa derivada de los intervalos (P9.2 §4.3/§5).
  # Solo cuenta afectación real: tecnica/degradacion/intermitencia.
  # Exclusiones y reconocidas son tratamiento, no afectación.
  def derived_impact
    kinds = []
    return 'Pendiente de clasificación' unless assurance_case
    assurance_case.circuits.includes(:intervals).each do |lc|
      lc.intervals.each do |t|
        next if t.start_at.nil? || t.end_at.nil? || t.end_at <= t.start_at
        kinds << t.kind.to_s
      end
    end
    aff = kinds & %w[tecnica degradacion intermitencia]
    return 'Pendiente de clasificación' if aff.empty?
    return 'Indisponibilidad' if aff == ['tecnica']
    return 'Degradación' if aff == ['degradacion']
    return 'Intermitencia' if aff == ['intermitencia']

    'Afectación mixta'
  end

  # Proveedores únicos de los circuitos (asociación individual preservada).
  def derived_providers
    out = []
    return out unless assurance_case
    assurance_case.circuits.each do |lc|
      snap = (JSON.parse(lc.snapshot_json || '{}') rescue {})
      p = snap['provider'] || snap['provider_name']
      out << p.to_s.strip unless p.to_s.strip.empty?
    end
    out.uniq.sort
  end

  # CIDs únicos de los circuitos (fuente de verdad del servicio).
  def derived_service_ids
    out = []
    return out unless assurance_case
    assurance_case.circuits.each do |lc|
      cid = (lc.carrier_ref.presence || lc.circuit).to_s.strip
      out << cid unless cid.empty?
    end
    out.uniq
  end

  # Cálculos autoritativos (el JS solo previsualiza). P9 + P9.2:
  # - downtime_minutes = unión temporal de intervalos TECNICA de los circuitos
  #   (sin duplicar tiempos simultáneos). Degradación/intermitencia NO imputan.
  # - Sin intervalos válidos: compatibilidad histórica con ventana contractual.
  # - difference = computable − reconocido; ANS Sí => conciliación automática.
  # - impact_type/provider/service_id se sincronizan con los derivados cuando
  #   hay circuitos (historia preservada si no hay asociaciones).
  # Retorna {campo => [antes, después]}.
  def recompute_derived!
    diffs = {}
    ranges = effective_tech_ranges
    if ranges.any?
      merged = merge_ranges(ranges)
      auto = (merged.sum { |s, e| e - s } / 60).to_i
    elsif contract_start_at && contract_end_at
      auto = ((contract_end_at - contract_start_at) / 60).to_i
    end
    # P9 §7: los intervalos son la fuente; sin técnica computable => 0
    # (la ventana contractual solo es compatibilidad histórica sin intervalos).
    if auto.nil?
      auto = if contract_start_at && contract_end_at
               ((contract_end_at - contract_start_at) / 60).to_i
             else
               0
             end
    end
    if downtime_minutes != auto
      diffs['downtime_minutes'] = [downtime_minutes, auto]
      self.downtime_minutes = auto
    end
    if !downtime_minutes.nil? && !acknowledged_minutes.nil?
      auto = downtime_minutes - acknowledged_minutes
      if difference_minutes != auto
        diffs['difference_minutes'] = [difference_minutes, auto]
        self.difference_minutes = auto
      end
    end
    unless ans_applies.nil?
      want = ans_applies ? true : false
      if conciliation_applies != want
        diffs['conciliation_applies'] = [conciliation_applies, want]
        self.conciliation_applies = want
      end
    end
    if assurance_case && assurance_case.circuits.any?
      di = derived_impact
      if di != 'Pendiente de clasificación' && impact_type != di
        diffs['impact_type'] = [impact_type, di]
        self.impact_type = di
      end
      dp = derived_providers
      if dp.any?
        joined = dp.join(', ')
        if provider != joined
          diffs['provider'] = [provider, joined]
          self.provider = joined
        end
      end
      ds = derived_service_ids
      if ds.any?
        joined = ds.join('; ')
        if service_id != joined
          diffs['service_id'] = [service_id, joined]
          self.service_id = joined
        end
      end
    end
    diffs
  end

  # Rangos efectivos [inicio, fin] de intervalos TECNICA de los circuitos del caso.
  # Excluye degradación, exclusiones y reconocidas (no son indisponibilidad total
  # y no deben sumarse como nuevas caídas). P9 §6-§7.
  def effective_tech_ranges
    return [] unless assurance_case
    out = []
    assurance_case.circuits.includes(:intervals).each do |lc|
      lc.intervals.each do |t|
        next unless t.kind.to_s == 'tecnica'
        next if t.start_at.nil? || t.end_at.nil? || t.end_at <= t.start_at
        out << [t.start_at, t.end_at]
      end
    end
    out
  end

  # Minutos por circuito y clase (para resúmenes C y validación cruzada D).
  # Claves por circuito: tech (suma bruta), tech_union (sin duplicar solapes),
  # deg, inter, excl, rec. Total: tech = suma bruta (circuito-minutos),
  # deg/inter/excl/rec sumados; la duración temporal usa unión global.
  def circuit_minutes
    per = Hash.new { |h, k| h[k] = { 'tech' => 0, 'tech_union' => 0, 'deg' => 0, 'inter' => 0, 'excl' => 0, 'rec' => 0 } }
    ranges = Hash.new { |h, k| h[k] = [] }
    return { 'total' => per['__t'], 'per_circuit' => {} } unless assurance_case
    assurance_case.circuits.includes(:intervals).each do |lc|
      lc.intervals.each do |t|
        next if t.start_at.nil? || t.end_at.nil? || t.end_at <= t.start_at
        mins = ((t.end_at - t.start_at) / 60).to_i
        key = case t.kind.to_s
              when 'tecnica' then 'tech'
              when 'degradacion' then 'deg'
              when 'intermitencia' then 'inter'
              when 'exclusion' then 'excl'
              when 'reconocida' then 'rec'
              else next
              end
        per[lc.id][key] += mins
        per['__t'][key] += mins
        ranges[lc.id] << [t.start_at, t.end_at] if key == 'tech'
      end
    end
    ranges.each do |cid, rr|
      per[cid]['tech_union'] = (merge_ranges(rr).sum { |s, e| e - s } / 60).to_i
    end
    { 'total' => per.delete('__t'), 'per_circuit' => per }
  end

  private

  def merge_ranges(ranges)
    sorted = ranges.sort_by(&:first)
    merged = []
    sorted.each do |s, e|
      if merged.empty? || s > merged[-1][1]
        merged << [s, e]
      else
        merged[-1][1] = e if e > merged[-1][1]
      end
    end
    merged
  end
end
