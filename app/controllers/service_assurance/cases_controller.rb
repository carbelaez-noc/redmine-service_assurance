# frozen_string_literal: true

module ServiceAssurance
  class CasesController < ApplicationController
    before_action :require_login
    before_action :find_case, only: %i[show update evaluate conciliate reopen]
    before_action :authorize_view, only: %i[index show]
    before_action :authorize_modify, only: %i[update evaluate conciliate]
    before_action :authorize_open, only: %i[open]

    helper :issues
    helper ServiceAssurance::CasesHelper
    include ServiceAssurance::CasesHelper

    def index
      scope = FibrazoServiceAssurance::SettingsResolver.eligible_scope
      field = FibrazoServiceAssurance::SettingsResolver.activation_field
      yes = FibrazoServiceAssurance::SettingsResolver.yes_values
      @status_filter = params[:sa_status].to_s
      @status_filter = nil unless ServiceAssuranceCase::STATUSES.include?(@status_filter)
      @carrier_filter = params[:sa_carrier].to_s.strip
      @eval_filter = params[:sa_eval].to_s.strip
      @from = params[:sa_from].to_s.strip
      @to = params[:sa_to].to_s.strip

      if field
        norm = yes.map { |v| ActiveRecord::Base.connection.quote(v) }.join(',')
        # Normaliza tildes/comillas/mayúsculas en SQL (SÍ=SI) sin full-scan:
        # el join filtra por custom_field_id (índice) + estado cerrado.
        scope = scope.joins("INNER JOIN custom_values cv_sa ON cv_sa.customized_id = issues.id AND cv_sa.customized_type = 'Issue' AND cv_sa.custom_field_id = #{field.id.to_i}")
                     .where("TRANSLATE(UPPER(TRIM(BOTH '\"' FROM cv_sa.value)), 'ÁÉÍÓÚÜ', 'AEIOU') IN (#{norm})")
      else
        scope = scope.none
      end
      scope = scope.where('issues.closed_on >= ?', Date.parse(@from).beginning_of_day) if @from.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      scope = scope.where('issues.closed_on <= ?', Date.parse(@to).end_of_day) if @to.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      # Casos SA y evaluación para filtros de estado/carrier/evaluador.
      scope = scope.joins('LEFT JOIN service_assurance_cases sac ON sac.issue_id = issues.id')
                   .joins('LEFT JOIN service_assurance_evaluations sae ON sae.case_id = sac.id')
      if @status_filter
        scope = scope.where('sac.status = ?', @status_filter)
      else
        # Por defecto: pendientes por evaluar + evaluados sin cierre.
        scope = scope.where("sac.status IS NULL OR sac.status IN ('pendiente','en_revision','por_conciliar')")
      end
      scope = scope.where('sae.provider ILIKE ?', "%#{@carrier_filter}%") if @carrier_filter.present?
      scope = scope.where('sac.assignee_id = ?', @eval_filter.to_i) if @eval_filter.match?(/\A\d+\z/)

      scope = scope.includes(:project, :status)
      @issue_count = scope.count
      @limit = per_page_option
      @paginator = Paginator.new(@issue_count, @limit, params['page'])
      @issues = scope.order('issues.closed_on DESC').limit(@limit).offset(@paginator.offset).to_a
      cases = ServiceAssuranceCase.where(issue_id: @issues.map(&:id)).includes(:evaluation, :assignee).to_a
      @case_by_issue = cases.index_by(&:issue_id)
      evaluated = ServiceAssuranceEvaluation.where.not(provider: [nil, '']).distinct.pluck(:provider).map(&:to_s).map(&:strip).reject(&:empty?).uniq
      @carrier_options = (FibrazoServiceAssurance::SettingsResolver.carrier_options | evaluated).first(200)
      assignee_ids = ServiceAssuranceCase.where.not(assignee_id: nil).distinct.pluck(:assignee_id)
      @evaluator_options = User.where(id: assignee_ids).order(:firstname).map do |u|
        full = "#{u.firstname} #{u.lastname}".strip
        [full.present? ? full : u.login, u.id]
      end
    end

    def show
      @evaluation = @sa_case.evaluation || @sa_case.build_evaluation
      @issue = @sa_case.issue
      @audits = @sa_case.audits.order(id: :desc).limit(50)
      @attachments = @issue.attachments.to_a
      @carriers = FibrazoServiceAssurance::SettingsResolver.carrier_options
      @carriers |= [@evaluation.provider.to_s.strip] if @evaluation.provider.present?
      @tab_states = FibrazoServiceAssurance::SettingsResolver.tab_states(@sa_case, @evaluation)
      @can_conciliate = allowed?(:manage_conciliations)
      @can_reopen = allowed?(:reopen_service_assurance)
      @readonly_issue = true
    end

    # Crea (idempotente) el caso desde un issue elegible y redirige al detalle.
    def open
      issue = Issue.find(params[:issue_id])
      sa_case = ServiceAssuranceCase.for_issue!(issue)
      redirect_to service_assurance_case_path(sa_case)
    rescue FibrazoServiceAssurance::Eligibility::OutOfScopeError => e
      flash[:error] = "Fuera de alcance: #{e.message}"
      redirect_to service_assurance_path
    end

    # Abre (crea idempotente) la evaluación desde un issue elegible.
    def evaluate
      redirect_to service_assurance_case_path(@sa_case)
    end

    # Flujo por botones (sin selector manual de estado):
    # save (guardar avance) / to_review (en revisión) / to_conciliate (por conciliar, permiso
    # conciliación) / close_accepted|close_rejected (conciliado + motivo, permiso conciliación)
    # / discard (no aplica). Cálculos autoritativos en servidor (JS solo previsualiza).
    TRANSITIONS = {
      'to_review' => 'en_revision',
      'to_conciliate' => 'por_conciliar',
      'to_evaluation' => 'pendiente',
      'close_accepted' => 'conciliado',
      'close_rejected' => 'conciliado',
      'discard' => 'no_aplica'
    }.freeze

    # Flujo lineal: pendiente va directo a conciliación (sin revisión intermedia).
    # P9.2.1: por_conciliar puede volver a pendiente (evaluación) sin reload.
    TRANSITION_FLOW = {
      'pendiente' => %w[save to_conciliate discard],
      'en_revision' => %w[save to_conciliate discard],
      'por_conciliar' => %w[save to_evaluation close_accepted close_rejected],
      'conciliado' => [],
      'no_aplica' => []
    }.freeze

    def update
      catch(:halt) { perform_update }
    rescue ActiveRecord::StaleObjectError
      # Sin re-lanzar: el lock ya cambió en DB, el cliente reintenta con el
      # lock fresco que devuelve este JSON (evita 500 por raise anidado).
      if request.xhr?
        render json: { ok: false, error: 'Otro evaluador guardó cambios. Reintentando con datos frescos…',
                       lock_version: ServiceAssuranceEvaluation.find(@evaluation.id).lock_version }, status: :conflict
      else
        flash.now[:error] = 'Otro evaluador guardó cambios mientras editaba. Recargue y reintente.'
        render_show
      end
    end

    def perform_update
      @evaluation = @sa_case.evaluation || @sa_case.build_evaluation
      # P9.2 §12: estado previo; el cierre vuelve final al caso y las
      # validaciones de intervalos/reconocimiento deben correr igual.
      was_final = @sa_case.final?
      # Motivos de catálogo (virtuales) se combinan en conciliation_notes
      # como "[CODIGO] observaciones". Histórico de texto libre intacto.
      if params[:evaluation].present?
        incoming = params[:evaluation].to_unsafe_h
        code = incoming['noaplica_reason'].to_s.strip.presence || incoming['rejection_reason'].to_s.strip.presence
        if code
          obs = incoming['conciliation_notes'].to_s.strip
          params[:evaluation] = params[:evaluation].merge('conciliation_notes' => "[#{code}] #{obs}".strip)
        end
      end
      attrs = params[:evaluation].present? ? evaluation_params : {}
      transition = params[:transition].to_s
      # En caso final no se muta nada sin reapertura (los botones no existen;
      # cualquier save entrante es espurio: autosave de página vieja o robot).
      if was_final && transition == 'save'
        return update_fail('Evaluación finalizada: requiere reapertura')
      end
      changed = []
      attrs.each do |k, v|
        old = @evaluation.send(k)
        changed << [k, old, v] if old.to_s != v.to_s
      end
      @evaluation.assign_attributes(attrs)
      # P9 P0: sin decisión ANS no hay flujo; con No, solo motivo + cierre.
      # Backend: ignorar campos contractuales cuando ans_applies == false.
      no_aplica_mode = @evaluation.ans_applies == false
      if no_aplica_mode
        %w[provider external_case service_id impact_type affected_customers reported_on
           reported_at contract_start_at contract_end_at acknowledged_minutes
           difference_minutes].each do |k|
          @evaluation.send("#{k}=", nil) if @evaluation.respond_to?("#{k}=")
        end
      end
      if transition.present? && !%w[save discard].include?(transition) && no_aplica_mode
        return update_fail('Sin aplicación de ANS solo puede guardar el motivo o cerrar como No aplica')
      end
      # Vencimiento de reclamación: se preserva el histórico sin recalcular.
      # (Campo retirado de la operación P9.2-cierre; sin obligatoriedad.)
      if @evaluation.claim_due_source.blank? && @evaluation.claim_due_on.present?
        @evaluation.claim_due_source = 'manual'
      end
      if transition.present? && transition != 'save'
        unless TRANSITIONS.key?(transition)
          return update_fail('Transición inválida')
        end
        unless (TRANSITION_FLOW[@sa_case.status] || []).include?(transition)
          return update_fail("Transición no disponible desde #{@sa_case.status}")
        end
        if %w[to_conciliate close_accepted close_rejected to_evaluation].include?(transition) && !allowed?(:manage_conciliations)
          return update_fail('Requiere permiso de conciliación')
        end
        if @sa_case.final? && !allowed?(:reopen_service_assurance)
          return update_fail('Evaluación finalizada: requiere permiso de reapertura')
        end
        new_status = TRANSITIONS[transition]
        changed << ['status', @sa_case.status, new_status] if @sa_case.status != new_status
        @sa_case.status = new_status
        if transition == 'close_accepted' && @evaluation.result.to_s.strip.empty?
          @evaluation.result = 'reconocida'
          changed << ['result', '', 'reconocida']
        elsif transition == 'close_rejected' && @evaluation.result.to_s.strip.empty?
          @evaluation.result = 'rechazada'
          changed << ['result', '', 'rechazada']
        end
        if transition == 'close_accepted'
          return update_fail('Cierre requiere fecha de reporte / envío') if @evaluation.reported_on.blank? && @evaluation.reported_at.blank?
          return update_fail('Cierre requiere tiempo reconocido') if @evaluation.acknowledged_minutes.nil?
          return update_fail('Cierre requiere motivo / observaciones de la conciliación') if @evaluation.conciliation_notes.to_s.strip.empty?
        end
        if transition == 'close_rejected'
          return update_fail('Cierre rechazado requiere motivo') if @evaluation.conciliation_notes.to_s.strip.empty?
          if @evaluation.catalog_code == 'OTRO' && @evaluation.catalog_text.empty?
            return update_fail('Con motivo Otro, las observaciones son obligatorias')
          end
        end
        if transition == 'discard'
          return update_fail('Indique el motivo de no aplica') if @evaluation.conciliation_notes.to_s.strip.empty?
          if @evaluation.catalog_code == 'OTRO' && @evaluation.catalog_text.empty?
            return update_fail('Con motivo Otro, las observaciones son obligatorias')
          end
          # P9.2 §3: el cierre No aplica preserva la decisión (ans=false) y el
          # motivo en la evaluación; el estado no_aplica + auditoría dan trazabilidad.
          if @evaluation.ans_applies != false
            changed << ['ans_applies', @evaluation.ans_applies, false]
            @evaluation.ans_applies = false
          end
          if @evaluation.conciliation_applies != false
            changed << ['conciliation_applies', @evaluation.conciliation_applies, false]
            @evaluation.conciliation_applies = false
          end
        end
      elsif @sa_case.final? && !allowed?(:reopen_service_assurance)
        return update_fail('Evaluación finalizada: requiere permiso de reapertura')
      end
      if @sa_case.assignee_id.nil?
        @sa_case.assignee_id = User.current.id
        changed << ['assignee', nil, User.current.login]
      end
      # Sin número de escalamiento ni ID de servicio no se avanza (guardar sí permite).
      # Conciliación exige B completa y devuelve TODOS los faltantes de una vez.
      if transition == 'to_conciliate'
        missing = evaluation_missing(@evaluation)
        return update_fail("Faltan campos para enviar a conciliación: #{missing.join(', ')}") if missing.any?
      elsif transition.present? && transition != 'save' && transition != 'discard' && transition != 'to_evaluation'
        if @evaluation.external_case.to_s.strip.empty?
          return update_fail('Requiere número de escalamiento al carrier para avanzar')
        end
        # service_id/impacto/proveedor se derivan de circuitos (P9.2 §4): solo
        # se exige que existan asociaciones con intervalos válidos.
        if @evaluation.assurance_case.nil? || @evaluation.assurance_case.circuits.empty?
          return update_fail('Requiere al menos un circuito asociado para avanzar')
        end
      end
      if @evaluation.real_start_at && @evaluation.real_end_at && @evaluation.real_end_at <= @evaluation.real_start_at
        return update_fail('Fin real debe ser posterior al inicio real')
      end
      if @evaluation.contract_start_at && @evaluation.contract_end_at && @evaluation.contract_end_at <= @evaluation.contract_start_at
        return update_fail('Fin a objetar debe ser posterior al inicio a objetar')
      end
      # P9.2.1: independencia de fechas — el ticket es solo referencia para
      # copiar fechas; no limita las fechas de la evaluación.
      bog_now = Time.now.in_time_zone('America/Bogota')
      { 'Inicio a objetar' => @evaluation.contract_start_at,
        'Fin a objetar' => @evaluation.contract_end_at }.each do |label, val|
        next if val.blank?
        return update_fail("#{label}: no puede ser fecha futura") if val.in_time_zone('America/Bogota') > bog_now
      end
      # Autoritativos en servidor (el JS solo previsualiza).
      @evaluation.recompute_derived!.each { |f, (o, n)| changed << [f, o, n] }
      ActiveRecord::Base.transaction do
        @evaluation.save!
        @sa_case.save!
        if !was_final
          rec_by_ix = params.key?(:circuit_links) ? reconcile_circuits!(params[:circuit_links], changed) : {}
          save_circuit_intervals!(params[:circuit_intervals], rec_by_ix, changed) if params.key?(:circuit_intervals)
          # P9 §7: recalcular tras guardar intervalos (fuente de tiempos).
          @evaluation.recompute_derived!.each { |f, (o, n)| changed << [f, o, n] }
          @evaluation.save!
          # P9.2 §12: el reconocimiento no supera lo objetado (solo en
          # transiciones, no en borradores save).
          if transition.present? && transition != 'save' && !@evaluation.acknowledged_minutes.nil? && !@evaluation.downtime_minutes.nil? && @evaluation.acknowledged_minutes > @evaluation.downtime_minutes
            return update_fail("El tiempo reconocido (#{@evaluation.acknowledged_minutes} min) no puede superar el tiempo objetado (#{@evaluation.downtime_minutes} min)")
          end
        end
        flag_stale_closures!
        changed.each { |f, o, n| ServiceAssuranceAudit.log(@sa_case.id, User.current.id, 'update', f, [o, n]) }
      end
      # Si update_fail lanzó Rollback dentro de la transacción, esta la tragó;
      # detener aquí para no renderizar éxito sobre un rollback.
      throw :halt if @_halted
      if request.xhr?
        render json: { ok: true, status: @sa_case.status, saved_at: Time.zone.now.strftime('%H:%M:%S'),
                       lock_version: @evaluation.lock_version,
                       downtime: @evaluation.downtime_minutes, difference: @evaluation.difference_minutes,
                       provider: @evaluation.provider, impact: @evaluation.impact_type,
                       acknowledged: @evaluation.acknowledged_minutes,
                       affected: @evaluation.affected_customers,
                       claim_due_on: @evaluation.claim_due_on&.strftime('%Y-%m-%d'),
                       circuit_minutes: @evaluation.circuit_minutes,
                       tab_states: FibrazoServiceAssurance::SettingsResolver.tab_states(@sa_case, @evaluation) }
        return
      end
      flash[:notice] = 'Avance guardado'
      redirect_to service_assurance_case_path(@sa_case)
    rescue CircuitError => e
      update_fail(e.message)
    end

    def update_fail(message)
      # Falla con rollback: el throw por sí solo NO revierte la transacción
      # (solo las excepciones lo hacen); sin el Rollback, un cierre inválido
      # quedaba confirmado aunque se respondiera 422.
      @_halted = true
      if request.xhr?
        render json: { ok: false, error: message }, status: :unprocessable_entity
      else
        flash.now[:error] = message
        render_show
      end
      raise ActiveRecord::Rollback if ActiveRecord::Base.connection.transaction_open?
      throw :halt
    end

    # Reconcilia circuitos asociados (chips del bloque B). Snapshot al asociar;
    # un cambio posterior en NetBox no altera evaluaciones guardadas.
    def reconcile_circuits!(links, changed)
      raw = links.respond_to?(:to_unsafe_h) ? links.to_unsafe_h : links
      incoming = Array(raw.is_a?(Hash) ? raw.values : raw)
      keep_ids = []
      rec_by_ix = {}
      incoming.each_with_index do |l, ix|
        h = l.respond_to?(:to_unsafe_h) ? l.to_unsafe_h : l.to_h
        nb_id = h['nb_id'].to_s.strip.presence&.to_i
        manual = h['manual_cid'].to_s.strip
        ref = h['carrier_ref'].to_s.strip
        note = h['note'].to_s.strip
        link_id = h['link_id'].to_s.strip.presence&.to_i
        existing = link_id ? @sa_case.circuits.find_by(id: link_id) : nil
        if nb_id
          cache = ServiceAssuranceNetboxCircuit.find_by(nb_id: nb_id)
          raise CircuitError, "Circuito NetBox #{nb_id} no está en caché" if cache.nil?
          snap = { 'nb_id' => cache.nb_id, 'cid' => cache.cid_original, 'provider' => cache.provider_name,
                   'capacity' => cache.capacity_label, 'description' => cache.description,
                   'captured_at' => Time.zone.now.strftime('%Y-%m-%d %H:%M') }
          attrs = { nb_circuit_id: nb_id, circuit: cache.cid_original, source: 'netbox',
                    carrier_ref: ref.presence || cache.cid_original, snapshot_json: snap.to_json, note: note.presence,
                    affected_capacity: h['affected_capacity'].to_s.strip.presence }
        elsif manual.present?
          raise CircuitError, 'Referencia manual requiere justificación (nota obligatoria)' if note.empty? && existing.nil?
          raise CircuitError, 'Referencia manual requiere justificación (nota obligatoria)' if manual.empty? || (note.empty? && existing&.note.to_s.strip.empty?)
          snap = { 'manual_cid' => manual, 'carrier_ref' => ref.presence || manual,
                   'pending_validation' => true, 'captured_at' => Time.zone.now.strftime('%Y-%m-%d %H:%M') }
          attrs = { nb_circuit_id: nil, circuit: manual, source: 'manual',
                    carrier_ref: ref.presence || manual, snapshot_json: snap.to_json, note: note.presence || existing&.note,
                    affected_capacity: h['affected_capacity'].to_s.strip.presence }
        elsif existing
          # Chip existente sin identificadores (p. ej. clon JS): preservar
          # snapshot y fuente; solo carrier_ref/nota.
          attrs = { carrier_ref: ref.presence || existing.carrier_ref, note: note.presence || existing.note }
        else
          raise CircuitError, 'Circuito sin identificador (NetBox o referencia manual)'
        end
        rec = existing || @sa_case.circuits.find_by(nb_circuit_id: nb_id, circuit: attrs[:circuit])
        if rec
          rec.update!(attrs)
        else
          rec = @sa_case.circuits.create!(attrs)
          changed << ['circuit_add', nil, attrs[:circuit]]
        end
        keep_ids << rec.id
        rec_by_ix[ix.to_s] = rec.id
      end
      removed = @sa_case.circuits.where.not(id: keep_ids)
      removed.each { |r| changed << ['circuit_del', r.circuit, nil] }
      removed.destroy_all
      rec_by_ix
    end

    # Intervalos propios por circuito (tiempos que difieren del general).
    # Solo toca intervalos ligados a circuitos; los generales se preservan.
    # P9.2.1: independencia de fechas — las fechas del ticket no limitan los
    # intervalos. Solo: fechas válidas, fin > inicio, sin futuro (Bogotá).
    def save_circuit_intervals!(raw_intervals, rec_by_ix, changed)
      hash = raw_intervals.respond_to?(:to_unsafe_h) ? raw_intervals.to_unsafe_h : raw_intervals
      hash = {} unless hash.is_a?(Hash)
      errors = []
      touched = []
      bog_now = Time.now.in_time_zone('America/Bogota')
      valid_kinds = ServiceAssuranceInterval::KINDS - %w[contractual]
      hash.each do |ix, rows_raw|
        rec_id = rec_by_ix[ix.to_s]
        next if rec_id.nil?
        link = @sa_case.circuits.find(rec_id)
        clabel = link.carrier_ref.to_s.strip.presence || 'Circuito'
        rows = parse_rows(rows_raw, %w[kind start_at end_at note uid], errors, clabel)
        return update_fail(errors.first) if errors.any?
        # P9.2.1: filas totalmente vacías se descartan (no aportan ni exigen).
        # Si nada con contenido: sin cambios (no borrar lo guardado).
        next if rows.empty?
        # P9.2.1: auditoría con valores anteriores y nuevos (quién/cuándo lo
        # aportan user_id/created_at del registro de auditoría).
        fmt = ->(arr) { arr.map { |k, s, e| "#{k} #{s.strftime('%Y-%m-%d %H:%M')}→#{e.strftime('%Y-%m-%d %H:%M')}" }.join('; ') }
        old_txt = fmt.call(link.intervals.order(:start_at, :end_at, :id).map { |t| [t.kind.to_s, t.start_at, t.end_at] })
        seen_ranges = []
        rows.each_with_index do |r, n|
          ruid = r['uid'].to_s.strip.presence || "fila #{n + 1}"
          tag = "#{clabel} · #{ruid}"
          return update_fail("#{tag}: tipo inválido") unless valid_kinds.include?(r['kind'].to_s)
          if r['start_at'].blank? || r['end_at'].blank?
            return update_fail("#{tag}: inicio y fin obligatorios (o retire la fila)")
          end
          begin
            s = Time.zone.parse(r['start_at'].to_s)
            e = Time.zone.parse(r['end_at'].to_s)
          rescue StandardError
            return update_fail("#{tag}: fechas inválidas")
          end
          return update_fail("#{tag}: el fin debe ser posterior al inicio") if e <= s
          return update_fail("#{tag}: no se permiten fechas futuras") if e.in_time_zone('America/Bogota') > bog_now || s.in_time_zone('America/Bogota') > bog_now
          if seen_ranges.any? { |(os, oe, ok)| os == s && oe == e && ok == r['kind'].to_s }
            return update_fail("#{tag}: intervalo duplicado")
          end
          if seen_ranges.any? { |(os, oe, _)| (s < oe) && (os < e) }
            return update_fail("#{tag}: se solapa con otro intervalo del mismo circuito")
          end
          seen_ranges << [s, e, r['kind'].to_s]
        end
        link.intervals.destroy_all
        rows.each do |r|
          link.intervals.create!(case_id: @sa_case.id, kind: r['kind'], start_at: r['start_at'], end_at: r['end_at'], note: r['note'])
        end
        touched << link.id
        new_txt = fmt.call(rows.map { |r| [r['kind'].to_s, Time.zone.parse(r['start_at'].to_s), Time.zone.parse(r['end_at'].to_s)] })
        changed << ['circuit_times', "#{link.carrier_ref}: #{old_txt.presence || 'sin intervalos'}", "#{rows.size} intervalo(s): #{new_txt}"] if rows.any? || old_txt.present?
      end
      # Circuitos sin filas enviadas conservan sus intervalos (no se asume nada).
    end


    class CircuitError < StandardError; end

    # Si una evaluación ya validada por el comité cambia, marca revisión
    # sin borrar el histórico (provider + periodo mensual como identificador).
    def flag_stale_closures!
      prov = @evaluation.provider.to_s.strip
      ref = @evaluation.contract_end_at || @evaluation.real_end_at
      return if prov.empty? || ref.nil?
      periodo = ref.strftime('%Y-%m')
      cl = ServiceAssuranceMonthlyClosure.find_by(provider: prov, periodo: periodo)
      return if cl.nil? || cl.validated_at.nil? || cl.needs_review?
      cl.update!(needs_review: true)
      ServiceAssuranceAudit.log(@sa_case.id, User.current.id, 'monthly_review', periodo, ['validado', 'requiere revisión'])
    end

    # Campos obligatorios de B para poder enviar a conciliación.
    # provider/service_id/impacto se derivan de los circuitos (no se exigen
    # manuales); los intervalos son la fuente de tiempos. P9.2 §4.
    def evaluation_missing(ev)
      missing = []
      if ev.assurance_case && ev.assurance_case.circuits.any?
        if ev.derived_providers.empty?
          missing << 'Proveedor'
        end
      else
        missing << 'Proveedor' if ev.provider.to_s.strip.empty?
        missing << 'Al menos un circuito asociado en C' unless ev.assurance_case && ev.assurance_case.circuits.any?
      end
      missing << 'Número de escalamiento carrier' if ev.external_case.to_s.strip.empty?
      missing << 'Clientes afectados' if ev.affected_customers.nil?
      missing << '¿Aplica ANS?' if ev.ans_applies.nil?
      if ev.assurance_case
        n_iv = ev.assurance_case.circuits.joins(:intervals).where.not(service_assurance_intervals: { start_at: nil }).count
        missing << 'Al menos un intervalo válido en C (fuente de tiempos)' if n_iv.zero?
      end
      missing
    end

    def conciliate
      authorize_modify(:manage_conciliations)
      @sa_case.update!(status: 'por_conciliar')
      ServiceAssuranceAudit.log(@sa_case.id, User.current.id, 'conciliate', 'status', nil)
      redirect_to service_assurance_case_path(@sa_case)
    end

    # Búsqueda de circuitos NetBox en caché local (solo lectura).
    def netbox_search
      return render_403 unless allowed?(:view_service_assurance)
      q = params[:q].to_s.strip
      provider = params[:provider].to_s.strip
      scope = ServiceAssuranceNetboxCircuit.where(in_inventory: true).order(:provider_name, :cid_original).limit(200)
      scope = scope.where(provider_name: provider) if provider.present?
      rows = scope.to_a.select { |c| c.matches?(q) }.first(20).map do |c|
        { nb_id: c.nb_id, cid: c.cid_original, provider: c.provider_name,
          capacity: c.capacity_label, type: c.circuit_type, status: c.status,
          description: c.description.presence || '—',
          endpoints: 'Sin información', url: c.url,
          updated: c.nb_updated_at&.strftime('%Y-%m-%d %H:%M') }
      end
      render json: { ok: true, count: rows.size, rows: rows }
    end

    def netbox_sync
      return render_403 unless User.current.admin?
      res = FibrazoServiceAssurance::NetboxSync.run(manual: true)
      flash[res.ok ? :notice : :error] = res.ok ? "NetBox sincronizado: #{res.synced} circuitos" : "Sync NetBox falló: #{res.errors.join('; ')}"
      redirect_to '/settings/plugin/fibrazo_service_assurance'
    end

    # Exporta los casos del periodo en formato de entrega al carrier (XLSX).
    def netbox_token
      return render_403 unless User.current.admin?
      ok = FibrazoServiceAssurance::NetboxTokenStore.save(params[:token].to_s)
      if request.xhr?
        render json: { ok: ok, message: ok ? 'Token actualizado y cifrado' : 'Token vacío: sin cambios' }
        return
      end
      flash[ok ? :notice : :error] = ok ? 'Token NetBox guardado cifrado' : 'Token vacío: sin cambios'
      redirect_to '/service_assurance/admin'
    end

    def export
      unless allowed?(:view_service_assurance)
        return render_403
      end
      from = params[:sa_from].to_s.strip
      to = params[:sa_to].to_s.strip
      carrier = params[:sa_carrier].to_s.strip
      only_id = params[:id].to_s.strip
      cases = ServiceAssuranceCase.includes(:issue, :evaluation, :assignee, circuits: :intervals)
      if only_id.present?
        cases = cases.where(id: only_id.to_i)
      else
        if from.match?(/\A\d{4}-\d{2}-\d{2}\z/) || to.match?(/\A\d{4}-\d{2}-\d{2}\z/)
          cases = cases.joins(:issue)
          cases = cases.where('issues.closed_on >= ?', Date.parse(from).beginning_of_day) if from.match?(/\A\d{4}-\d{2}-\d{2}\z/)
          cases = cases.where('issues.closed_on <= ?', Date.parse(to).end_of_day) if to.match?(/\A\d{4}-\d{2}-\d{2}\z/)
        end
      end
      list = cases.order(:id).limit(2000).to_a
      if carrier.present?
        list.select! do |sa|
          provs = [sa.evaluation&.provider.to_s]
          sa.circuits.each do |lc|
            snap = (JSON.parse(lc.snapshot_json || '{}') rescue {})
            provs << snap['provider'].to_s << snap['provider_name'].to_s
          end
          provs.join(' ').downcase.include?(carrier.downcase)
        end
      end
      filtros = []
      filtros << "caso=#{only_id}" if only_id.present?
      filtros << "desde=#{from}" if from.present?
      filtros << "hasta=#{to}" if to.present?
      filtros << "carrier=#{carrier}" if carrier.present?
      meta = { filtros: filtros.join('; ').presence || 'sin filtros (bandeja completa)',
               periodo: [from.presence || '…', to.presence || '…'].join(' a '),
               base_url: request.base_url }
      data = FibrazoServiceAssurance::CarrierXlsx.build(list, meta)
      send_data data, filename: "service_assurance_#{only_id.presence || Date.today.strftime('%Y%m%d')}.xlsx",
                      type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
    end

    def reopen
      unless allowed?(:reopen_service_assurance)
        return render_403
      end
      @sa_case.update!(status: 'en_revision')
      ServiceAssuranceAudit.log(@sa_case.id, User.current.id, 'reopen', 'status', nil)
      redirect_to service_assurance_case_path(@sa_case)
    end

    private

    def sa_fmt(value)
      value.respond_to?(:strftime) ? value.strftime('%Y-%m-%d %H:%M') : value.to_s
    end

    def render_show
      @evaluation ||= @sa_case.evaluation || @sa_case.build_evaluation
      @issue = @sa_case.issue
      @audits = @sa_case.audits.order(id: :desc).limit(50)
      @attachments = @issue.attachments.to_a
      @carriers = FibrazoServiceAssurance::SettingsResolver.carrier_options
      @carriers |= [@evaluation.provider.to_s.strip] if @evaluation.provider.present?
      @tab_states = FibrazoServiceAssurance::SettingsResolver.tab_states(@sa_case, @evaluation)
      @can_conciliate = allowed?(:manage_conciliations)
      @can_reopen = allowed?(:reopen_service_assurance)
      render :show
    end

    # Filas repetidas `name[][campo]`: llegan como ActionController::Parameters.
    # Filas totalmente vacías se ignoran; el resto se valida servidor.
    def parse_rows(raw, allowed, errors, prefix = nil)
      return [] if raw.nil?
      hash = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw
      rows = hash.is_a?(Hash) ? hash.values : Array(hash)
      out = []
      rows.each_with_index do |row, idx|
        next unless row.is_a?(Hash)
        row = row.slice(*allowed)
        # P9.2.1: uid estable para asociar errores; no cuenta como contenido.
        uid = row['uid'].to_s.strip.presence
        next if row.except('uid').values.all? { |v| v.to_s.strip.empty? }
        tag = prefix ? "#{prefix} · #{uid || "fila #{idx + 1}"}" : "#{uid || "Fila #{idx + 1}"}"
        if allowed.include?('circuit') && row['circuit'].to_s.strip.empty?
          errors << "#{tag}: circuito requerido"
          next
        end
        if allowed.include?('kind')
          unless ServiceAssuranceInterval::KINDS.include?(row['kind'].to_s)
            errors << "#{tag}: tipo de intervalo inválido"
            next
          end
          %w[start_at end_at].each do |k|
            begin
              row[k] = Time.zone.parse(row[k].to_s) if row[k].present?
            rescue StandardError
              row[k] = nil
            end
          end
          if row['start_at'].blank? || row['end_at'].blank?
            errors << "#{tag}: inicio y fin requeridos"
            next
          end
          if row['end_at'] <= row['start_at']
            errors << "#{tag}: fin debe ser posterior al inicio"
            next
          end
        end
        out << row
      end
      out
    end

    def find_case
      # POST evaluate puede llegar con issue_id (crea idempotente) o id de caso.
      if params[:issue_id].present?
        issue = Issue.find(params[:issue_id])
        @sa_case = ServiceAssuranceCase.for_issue!(issue)
      else
        @sa_case = ServiceAssuranceCase.find(params[:id])
      end
    rescue FibrazoServiceAssurance::Eligibility::OutOfScopeError => e
      flash[:error] = "Fuera de alcance: #{e.message}"
      return redirect_to(service_assurance_path)
    end

    def authorize_view
      deny_unless(allowed?(:view_service_assurance))
    end

    def authorize_open
      deny_unless(allowed?(:evaluate_service_assurance))
    end

    def authorize_modify(action = nil)
      perm = action || (params[:action] == 'conciliate' ? :manage_conciliations : :evaluate_service_assurance)
      deny_unless(allowed?(perm))
    end

    def allowed?(perm)
      return true if User.current.admin?
      # Nómina explícita: si está configurada, solo ellos (+admins) entran al módulo.
      roster = Array(Setting.plugin_fibrazo_service_assurance['allowed_user_ids']).map(&:to_i).reject(&:zero?)
      return roster.include?(User.current.id) if roster.any?
      project = @sa_case&.issue&.project
      return User.current.allowed_to?(perm, project) if project
      User.current.projects.to_a.any? { |p| User.current.allowed_to?(perm, p) }
    rescue StandardError
      false
    end

    def deny_unless(ok)
      render_403 unless ok
    end

    def evaluation_params
      # downtime/difference/conciliation/result: calculados o derivados en servidor, no editables.
      params.require(:evaluation).permit(
        :lock_version,
        :provider, :external_case, :service_id, :impact_type,
        :real_start_at, :real_end_at, :affected_customers, :observations,
        :ans_applies, :reported_on, :reported_at, :contract_start_at, :contract_end_at,
        :exclusions, :noaplica_reason, :rejection_reason,
        :acknowledged_minutes, :conciliation_notes,
        :credit_requested, :credit_granted, :sent_on, :claim_due_on, :claim_due_source, :credit_note_ref,
        :compensation_status, :compensation_received
      )
    end
  end
end
