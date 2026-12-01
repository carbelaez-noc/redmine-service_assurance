# frozen_string_literal: true

class ServiceAssuranceEvaluation < ActiveRecord::Base
  belongs_to :assurance_case, class_name: 'ServiceAssuranceCase', foreign_key: 'case_id'

  validates :case_id, presence: true, uniqueness: true

  # Cálculos autoritativos (el JS solo previsualiza). P9:
  # - downtime_minutes = unión temporal de intervalos TECNICA de los circuitos
  #   (sin duplicar tiempos simultáneos). Degradación NO imputa como caída.
  # - Sin intervalos válidos: compatibilidad histórica con ventana contractual.
  # - difference = computable − reconocido; ANS Sí => conciliación automática.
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
  # Claves: total: {tech:, deg:, excl:, rec:}, per_circuit: {circuit_id: {...}}.
  def circuit_minutes
    per = Hash.new { |h, k| h[k] = { 'tech' => 0, 'deg' => 0, 'excl' => 0, 'rec' => 0 } }
    return { 'total' => per['__t'], 'per_circuit' => {} } unless assurance_case
    assurance_case.circuits.includes(:intervals).each do |lc|
      lc.intervals.each do |t|
        next if t.start_at.nil? || t.end_at.nil? || t.end_at <= t.start_at
        mins = ((t.end_at - t.start_at) / 60).to_i
        key = case t.kind.to_s
              when 'tecnica' then 'tech'
              when 'degradacion' then 'deg'
              when 'exclusion' then 'excl'
              when 'reconocida' then 'rec'
              else next
              end
        per[lc.id][key] += mins
        per['__t'][key] += mins
      end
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
