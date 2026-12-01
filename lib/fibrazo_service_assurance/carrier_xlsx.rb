# frozen_string_literal: true

require 'zip'

module FibrazoServiceAssurance
  # XLSX profesional de 5 hojas (P9.2 §13). Sin gemas nuevas (rubyzip presente).
  # Fuente única: objetos ServiceAssuranceCase con evaluation/circuitos/intervalos.
  # Sin componente económico (economics siempre false en esta versión).
  class CarrierXlsx
    HEADERS_RESUMEN = [
      'ID caso', 'Núm. ticket', 'Enlace ticket', 'Asunto', 'Ciudad',
      'Fecha creación', 'Inicio real de falla', 'Fin real de falla',
      'Fecha cierre del ticket', 'Estado de evaluación', 'Aplica ANS',
      'Motivo de no aplicación', 'Evaluador', 'Proveedor(es)',
      'Núm. escalamiento', 'Tipo de afectación consolidado',
      'Clientes afectados', 'Circuitos asociados', 'Segmentos (intervalos)',
      'Indisponibilidad acumulada (min)', 'Indisponibilidad (legible)',
      'Afectación acumulada de circuitos (min)',
      'Degradación (min)', 'Intermitencia (min)', 'Tiempo excluido (min)',
      'Tiempo reconocido (min)', 'Diferencia (min)',
      'Fecha de reporte', 'Fecha de reclamación',
      'Motivo (catálogo)', 'Observaciones de conciliación',
      'Resultado de conciliación', 'Observaciones generales',
      'Observaciones de cierre', 'Fecha de última actualización'
    ].freeze

    HEADERS_CIRCUITOS = [
      'ID caso', 'Núm. ticket', 'ID asociación', 'ID NetBox',
      'Proveedor', 'CID original completo', 'Referencia carrier',
      'Nombre o descripción del servicio', 'Capacidad registrada',
      'Unidad de capacidad', 'Fuente del circuito', 'Nota general',
      'Segmentos (intervalos)', 'Indisponibilidad acumulada (min)',
      'Degradación (min)', 'Intermitencia (min)', 'Tiempo excluido (min)',
      'Tiempo reconocido (min)', 'Diferencia circuito (min)'
    ].freeze

    HEADERS_SEGMENTOS = [
      'ID caso', 'Núm. ticket', 'ID asociación', 'ID segmento',
      'Proveedor', 'CID completo', 'Tipo de afectación',
      'Causa o naturaleza', 'Inicio', 'Fin', 'Duración (min)',
      'Duración (legible)', 'Tratamiento contractual',
      'Procedencia del segmento', 'Nota completa del segmento'
    ].freeze

    HEADERS_CONCILIACION = [
      'ID caso', 'Núm. ticket', 'Alcance', 'ID asociación',
      'Proveedor', 'CID', 'Tiempo objetado (min)',
      'Tiempo reconocido (min)', 'Tiempo excluido (min)',
      'Tiempo rechazado o no reconocido (min)', 'Diferencia (min)',
      'Motivo (catálogo)', 'Observaciones de conciliación',
      'Núm. escalamiento', 'Responsable de evaluación',
      'Fecha de reclamación', 'Fecha de decisión'
    ].freeze

    def self.build(cases, meta = {})
      new(cases, meta).to_bytes
    end

    def initialize(cases, meta = {})
      @cases = Array(cases)
      @meta = meta || {}
    end

    def to_bytes
      sh = sheets
      entries = {}
      entries['[Content_Types].xml'] = content_types(sh.size)
      entries['_rels/.rels'] = rels
      entries['xl/workbook.xml'] = workbook(sh)
      entries['xl/_rels/workbook.xml.rels'] = workbook_rels(sh)
      entries['xl/styles.xml'] = styles
      sh.each_with_index do |s, i|
        entries["xl/worksheets/sheet#{i + 1}.xml"] = sheet_xml(s, i)
        rels_h = hyperlinks_rels(s, i)
        entries["xl/worksheets/_rels/sheet#{i + 1}.xml.rels"] = sheet_rels(rels_h) if rels_h.any?
      end
      entries['xl/sharedStrings.xml'] = shared_strings(sh) if @sst.any?
      buf = Zip::OutputStream.write_buffer do |zio|
        entries.each do |name, content|
          zio.put_next_entry(name)
          zio.write(content)
        end
      end
      buf.string
    end

    def sheets
      @sheets ||= [
        { name: 'Resumen de casos', headers: HEADERS_RESUMEN, rows: resumen_rows, widths: resumen_widths },
        { name: 'Circuitos asociados', headers: HEADERS_CIRCUITOS, rows: circuito_rows, widths: circuitos_widths },
        { name: 'Segmentos e intervalos', headers: HEADERS_SEGMENTOS, rows: segmento_rows, widths: segmentos_widths },
        { name: 'Conciliación', headers: HEADERS_CONCILIACION, rows: conciliacion_rows, widths: conciliacion_widths },
        { name: 'Control y definiciones', headers: ['Campo', 'Valor'], rows: control_rows, widths: [34, 90] }
      ]
    end

    private

    # ---- tipos de celda ----
    def tx(v)
      s = v.to_s
      return { t: 'blank' } if s.empty?
      s = "'#{s}" if s.match?(/\A[=+\-@]/)
      { t: 's', v: sst(s) }
    end

    def sst(s)
      @sst ||= []
      @ssix ||= {}
      return @ssix[s] if @ssix.key?(s)
      @ssix[s] = @sst.size
      @sst << s
      @ssix[s]
    end

    def num(v)
      return { t: 'blank' } if v.nil? || v.to_s.strip.empty?
      { t: 'n', v: v.to_f, s: 3 }
    end

    def int(v)
      return { t: 'blank' } if v.nil? || v.to_s.strip.empty?
      { t: 'n', v: v.to_i, s: 3 }
    end

    def dt(v)
      return { t: 'blank' } if v.nil? || v.to_s.strip.empty?
      t = v.is_a?(String) ? (Time.zone.parse(v) rescue nil) : v
      return tx(v) if t.nil?
      t = t.in_time_zone('America/Bogota')
      { t: 'n', v: (t.to_f / 86_400) + 25_569, s: 4 }
    end

    def link(text, url)
      return tx(text) if url.to_s.empty?
      { t: 'link', text: text.to_s, url: url.to_s }
    end

    def human(mins)
      return '' if mins.nil?
      m = mins.to_i
      return "#{m} min" if m < 60
      h, r = m.divmod(60)
      r.zero? ? "#{h} h" : "#{h} h #{r} min"
    end

    # ---- extracción ----
    def ev_of(sa)
      sa.evaluation
    end

    def issue_folio(issue)
      return '' if issue.nil?
      cf = issue.custom_field_values.find { |v| v.custom_field && v.custom_field.name.to_s.downcase.include?('folio') }
      cf ? cf.value.to_s : ''
    end

    def circ_minutes(sa)
      ev = ev_of(sa)
      ev ? ev.circuit_minutes : { 'total' => {}, 'per_circuit' => {} }
    end

    def union_min(ranges)
      tot = 0
      cur_s = nil
      cur_e = nil
      ranges.sort.each do |s, e|
        if cur_s.nil?
          cur_s, cur_e = s, e
        elsif s > cur_e
          tot += cur_e - cur_s
          cur_s, cur_e = s, e
        elsif e > cur_e
          cur_e = e
        end
      end
      tot += cur_e - cur_s unless cur_s.nil?
      (tot / 60).to_i
    end

    def tech_ranges(sa)
      out = []
      sa.circuits.each do |lc|
        lc.intervals.each do |t|
          next unless t.kind.to_s == 'tecnica'
          next if t.start_at.nil? || t.end_at.nil? || t.end_at <= t.start_at
          out << [t.start_at, t.end_at]
        end
      end
      out
    end

    def ticket_url(issue)
      return '' if issue.nil? || @meta[:base_url].to_s.empty?
      "#{@meta[:base_url]}/issues/#{issue.id}"
    end

    def resumen_rows
      @cases.map do |sa|
        ev = ev_of(sa)
        issue = sa.issue
        snap = sa.original_snapshot || {}
        cm = circ_minutes(sa)
        tot = cm['total'] || {}
        n_iv = sa.circuits.sum { |lc| lc.intervals.size }
        union = union_min(tech_ranges(sa))
        brute = (tot['tech'] || 0).to_i
        [
          tx(sa.id), tx(issue&.id), link(issue_folio(issue).presence || "Ticket #{issue&.id}", ticket_url(issue)),
          tx(issue&.subject), tx(snap.dig('ciudad', 'raw')),
          dt(sa.created_at), dt(snap.dig('inicio', 'raw')), dt(snap.dig('fin', 'raw')),
          dt(issue&.closed_on), tx(sa_status_label(sa.status)),
          tx(ev.nil? ? '' : (ev.ans_applies.nil? ? 'Sin evaluar' : (ev.ans_applies ? 'Sí' : 'No'))),
          tx(ev&.conciliation_notes), tx(assignee_login(sa)), tx(ev&.provider),
          tx(ev&.external_case), tx(ev&.impact_type), int(ev&.affected_customers),
          int(sa.circuits.size), int(n_iv),
          int(ev&.downtime_minutes), tx(human(ev&.downtime_minutes)),
          int(brute),
          int(tot['deg']), int(tot['inter']), int(tot['excl']),
          int(ev&.acknowledged_minutes), int(ev&.difference_minutes),
          dt(ev&.reported_at), dt(ev&.sent_on),
          tx(motivo_label(sa, ev)), tx(ev&.catalog_text),
          tx(ev&.result), tx(ev&.observations), tx(ev&.conciliation_notes),
          dt(ev&.updated_at || sa.updated_at)
        ]
      end
    end

    def circuito_rows
      rows = []
      @cases.each do |sa|
        ev = ev_of(sa)
        issue = sa.issue
        cm = circ_minutes(sa)['per_circuit'] || {}
        sa.circuits.each do |lc|
          snap = (JSON.parse(lc.snapshot_json || '{}') rescue {})
          m = cm[lc.id] || {}
          cap_raw = snap['capacity'] || snap['capacity_label']
          cap, unit = split_capacity(cap_raw)
          n_iv = lc.intervals.size
          union = union_min(lc.intervals.select { |t| t.kind.to_s == 'tecnica' && t.start_at && t.end_at && t.end_at > t.start_at }.map { |t| [t.start_at, t.end_at] })
          rows << [
            tx(sa.id), tx(issue&.id), tx(lc.id), tx(lc.nb_circuit_id),
            tx(snap['provider'] || snap['provider_name'] || ev&.provider),
            tx(snap['cid'] || lc.circuit), tx(lc.carrier_ref),
            tx(snap['description']), tx(cap), tx(unit),
            tx(lc.source == 'netbox' ? 'NetBox' : 'Manual'),
            tx(lc.note), int(n_iv),
            int(union), int(m['deg']), int(m['inter']),
            int(m['excl']), int(m['rec']),
            tx(union - (m['rec'] || 0).to_i - (m['excl'] || 0).to_i)
          ]
        end
      end
      rows
    end

    def segmento_rows
      rows = []
      @cases.each do |sa|
        issue = sa.issue
        sa.circuits.each do |lc|
          snap = (JSON.parse(lc.snapshot_json || '{}') rescue {})
         prov = snap['provider'] || snap['provider_name']
          cid = snap['cid'] || lc.circuit
          lc.intervals.order(:start_at, :end_at, :id).each do |t|
            mins = (t.start_at && t.end_at && t.end_at > t.start_at) ? ((t.end_at - t.start_at) / 60).to_i : nil
            rows << [
              tx(sa.id), tx(issue&.id), tx(lc.id), tx(t.id),
              tx(prov), tx(cid), tx(kind_label(t.kind)),
              tx(t.note.to_s.strip.empty? ? '' : causa_hint(t.note)),
              dt(t.start_at), dt(t.end_at), int(mins), tx(human(mins)),
              tx(tratamiento(t.kind)), tx(procedencia(t)),
              tx(t.note)
            ]
          end
        end
      end
      rows
    end

    def conciliacion_rows
      rows = []
      @cases.each do |sa|
        ev = ev_of(sa)
        issue = sa.issue
        cm = circ_minutes(sa)
        tot = cm['total'] || {}
        per = cm['per_circuit'] || {}
        obj = ev&.downtime_minutes
        rec_g = ev&.acknowledged_minutes
        excl_g = (tot['excl'] || 0).to_i
        if per.any?
          sa.circuits.each do |lc|
            m = per[lc.id] || {}
            snap = (JSON.parse(lc.snapshot_json || '{}') rescue {})
            obj_c = (m['tech_union'] || 0).to_i
            rec_c = (m['rec'] || 0).to_i
            excl_c = (m['excl'] || 0).to_i
            rows << [
              tx(sa.id), tx(issue&.id), tx('Por circuito'), tx(lc.id),
              tx(snap['provider'] || snap['provider_name']),
              tx(snap['cid'] || lc.circuit),
              int(obj_c), int(rec_c), int(excl_c),
              int(obj_c - rec_c - excl_c),
              int(obj_c - rec_c),
              tx(motivo_label(sa, ev)), tx(ev&.catalog_text),
              tx(ev&.external_case), tx(assignee_login(sa)),
              dt(ev&.sent_on), dt(ev&.updated_at)
            ]
          end
        end
        rows << [
          tx(sa.id), tx(issue&.id), tx('Consolidado del caso'), tx(''),
          tx(ev&.provider), tx(''), int(obj), int(rec_g), int(excl_g),
          tx(rec_g.nil? || obj.nil? ? '' : obj.to_i - rec_g.to_i - excl_g),
          tx(ev&.difference_minutes),
          tx(motivo_label(sa, ev)), tx(ev&.catalog_text),
          tx(ev&.external_case), tx(assignee_login(sa)),
          dt(ev&.sent_on), dt(ev&.updated_at)
        ]
      end
      rows
    end

    def control_rows
      n_iv = @cases.sum { |sa| sa.circuits.sum { |lc| lc.intervals.size } }
      n_lc = @cases.sum { |sa| sa.circuits.size }
      pend = @cases.count { |sa| %w[pendiente por_conciliar].include?(sa.status) }
      [
        [{ t: 's', v: sst('Fecha de generación') }, dt(Time.zone.now)],
        [{ t: 's', v: sst('Zona horaria') }, tx('America/Bogota')],
        [{ t: 's', v: sst('Filtros aplicados') }, tx(@meta[:filtros].to_s)],
        [{ t: 's', v: sst('Periodo exportado') }, tx(@meta[:periodo].to_s)],
        [{ t: 's', v: sst('Casos incluidos') }, int(@cases.size)],
        [{ t: 's', v: sst('Circuitos asociados') }, int(n_lc)],
        [{ t: 's', v: sst('Segmentos (intervalos)') }, int(n_iv)],
        [{ t: 's', v: sst('Casos pendientes de validación') }, int(pend)],
        [{ t: 's', v: sst('Definición: Indisponibilidad acumulada') }, tx('Unión temporal de intervalos de indisponibilidad de todos los circuitos, sin duplicar tiempos simultáneos.')],
        [{ t: 's', v: sst('Definición: Afectación acumulada de circuitos') }, tx('Suma de minutos de indisponibilidad por circuito (circuito-minutos). Con varios circuitos simultáneos supera la duración temporal del incidente.')],
        [{ t: 's', v: sst('Definición: Exclusión') }, tx('Segmento que no computa como indisponibilidad contractual. No elimina el hecho técnico original.')],
        [{ t: 's', v: sst('Definición: Reconocido') }, tx('Tiempo aceptado en conciliación. No representa una nueva caída.')],
        [{ t: 's', v: sst('Criterio de consolidación') }, tx('Los totales se calculan por unión de rangos superpuestos del mismo circuito y entre circuitos. La suma bruta de segmentos puede superar el consolidado.')],
        [{ t: 's', v: sst('Advertencia') }, tx('Casos pendientes o por conciliar contienen cifras preliminares sujetas a validación del comité.')],
        [{ t: 's', v: sst('Componente económico') }, tx('Deshabilitado por decisión del NOC. Este archivo no contiene valores monetarios; los históricos se preservan en la base de datos.')]
      ]
    end

    def sa_status_label(st)
      { 'pendiente' => 'Pendiente', 'por_conciliar' => 'Por conciliar', 'conciliado' => 'Conciliado', 'no_aplica' => 'No aplica' }[st.to_s] || st.to_s
    end

    def assignee_login(sa)
      sa.assignee ? sa.assignee.login : ''
    end

    # Etiqueta del motivo según estado: no_aplica usa catálogo de no
    # aplicación; conciliado usa catálogo de rechazo; histórico sin
    # código muestra su texto íntegro.
    def motivo_label(sa, ev)
      return '' if ev.nil?
      code = ev.catalog_code
      return ev.conciliation_notes.to_s if code.nil?
      key = sa.status.to_s == 'no_aplica' ? 'noaplica_reasons' : 'rejection_reasons'
      FibrazoServiceAssurance::SettingsResolver.reason_label(key, code)
    end

    def kind_label(k)
      ServiceAssuranceInterval::KIND_LABELS[k.to_s] || k.to_s
    end

    def tratamiento(k)
      case k.to_s
      when 'tecnica' then 'Computable'
      when 'degradacion' then 'Computable (degradación)'
      when 'intermitencia' then 'Computable (intermitencia)'
      when 'exclusion' then 'Excluido'
      when 'reconocida' then 'Reconocido'
      else 'Pendiente de validación'
      end
    end

    def causa_hint(note)
      n = note.to_s.strip
      cfg = n.match?(/configuraci.n/i) ? 'Configuración; ' : ''
      "#{cfg}#{n[0, 60]}"
    end

    def procedencia(t)
      t.note.to_s.include?('fechas del ticket') ? 'Copiado del ticket' : 'Registro manual del evaluador'
    end

    def split_capacity(raw)
      return ['', ''] if raw.to_s.strip.empty? || raw.to_s.strip == '—'
      s = raw.to_s.strip
      if (m = s.match(/([\d.,]+)\s*(Gbps|Mbps|Kbps|G|M|K)?/i))
        v = m[1]
        u = (m[2] || '').downcase
        unit = u.start_with?('g') ? 'Gbps' : (u.start_with?('m') ? 'Mbps' : (u.start_with?('k') ? 'Kbps' : ''))
        return [v, unit]
      end
      [s, '']
    end

    # ---- XML ----
    def esc_xml(s)
      s.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;')
    end

    def cell_xml(ref, c, link_id = nil)
      case c[:t]
      when 'blank' then "<c r=\"#{ref}\"/>"
      when 'n' then "<c r=\"#{ref}\" t=\"n\" s=\"#{c[:s] || 0}\"><v>#{c[:v]}</v></c>"
      when 'link' then "<c r=\"#{ref}\" t=\"s\" s=\"5\"><v>#{c[:text] ? sst(c[:text]) : 0}</v></c>"
      else "<c r=\"#{ref}\" t=\"s\" s=\"#{c[:s] || 0}\"><v>#{c[:v] || 0}</v></c>"
      end
    end

    def row_xml(num, values, style, link_base = nil)
      cells = values.each_with_index.map do |v, i|
        ref = "#{col_name(i)}#{num}"
        if v.is_a?(Hash) && v[:t] == 'link'
          link_base[:n] += 1
          rid = "rIdL#{link_base[:n]}"
          link_base[:map][ref] = [rid, v[:url]]
          "<c r=\"#{ref}\" t=\"s\" s=\"5\"><v>#{sst(v[:text].to_s)}</v></c>"
        elsif v.is_a?(Hash)
          cell_xml(ref, v)
        else
          cell_xml(ref, { t: 's', v: sst(v.to_s), s: style })
        end
      end.join
      "<row r=\"#{num}\">#{cells}</row>"
    end

    def col_name(idx)
      name = ''
      n = idx + 1
      while n.positive?
        n, r = (n - 1).divmod(26)
        name = (65 + r).chr + name
      end
      name
    end

    def sheet_xml(sh, idx)
      link_base = { n: 0, map: {} }
      @link_maps ||= {}
      xml = ['<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
             '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">']
      ncols = sh[:headers].size
      last_col = col_name(ncols - 1)
      nrows = sh[:rows].size + 1
      xml << "<dimension ref=\"A1:#{last_col}#{nrows}\"/>"
      xml << '<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>'
      widths = sh[:widths] || []
      if widths.any?
        cols = widths.each_with_index.map { |w, i| "<col min=\"#{i + 1}\" max=\"#{i + 1}\" width=\"#{w}\" customWidth=\"1\"/>" }.join
        xml << "<cols>#{cols}</cols>"
      end
      xml << '<sheetData>'
      xml << row_xml(1, sh[:headers], 1)
      sh[:rows].each_with_index { |row, i| xml << row_xml(i + 2, row, 0, link_base) }
      xml << '</sheetData>'
      if nrows > 1
        xml << "<autoFilter ref=\"A1:#{last_col}#{nrows}\"/>"
      end
      if link_base[:map].any?
        hyps = link_base[:map].map { |ref, (rid, _)| "<hyperlink ref=\"#{ref}\" r:id=\"#{rid}\"/>" }.join
        xml << "<hyperlinks>#{hyps}</hyperlinks>"
      end
      @link_maps[idx] = link_base[:map]
      xml << '</worksheet>'
      xml.join
    end

    def hyperlinks_rels(_sh, idx)
      (@link_maps[idx] || {}).map { |_, (rid, url)| [rid, url] }
    end

    def sheet_rels(rels_h)
      items = rels_h.map { |rid, url| "<Relationship Id=\"#{rid}\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink\" Target=\"#{esc_xml(url)}\" TargetMode=\"External\"/>" }.join
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">#{items}</Relationships>
      XML
    end

    def shared_strings(_sheets)
      items = (@sst || []).map { |s| "<si><t xml:space=\"preserve\">#{esc_xml(s)}</t></si>" }.join
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="#{(@sst || []).size}" uniqueCount="#{(@sst || []).size}">#{items}</sst>
      XML
    end

    def content_types(n)
      sheets_ct = (1..n).map { |i| "<Override PartName=\"/xl/worksheets/sheet#{i}.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }.join
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>#{sheets_ct}<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/><Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/></Types>
      XML
    end

    def rels
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
      XML
    end

    def workbook(sheets)
      items = sheets.each_with_index.map { |sh, i| "<sheet name=\"#{esc_xml(sh[:name])}\" sheetId=\"#{i + 1}\" r:id=\"rId#{i + 1}\"/>" }.join
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>#{items}</sheets></workbook>
      XML
    end

    def workbook_rels(sheets)
      items = sheets.each_with_index.map { |_, i| "<Relationship Id=\"rId#{i + 1}\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet#{i + 1}.xml\"/>" }.join
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">#{items}<Relationship Id=\"rId#{sheets.size + 1}\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/></Relationships>
      XML
    end

    def styles
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts><font><sz val="11"/></font><font><b/><sz val="11"/></font><font><color rgb="FF0563C1"/><u/><sz val="11"/></font></fonts><fills><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FFD9E1F2"/><bgColor indexed="64"/></patternFill></fill></fills><borders><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf/></cellStyleXfs><cellXfs count="6"><xf fontId="0"/><xf fontId="1" fillId="2" applyFont="1" applyFill="1"/><xf fontId="0" applyNumberFormat="1" numFmtId="164"/><xf fontId="0" applyNumberFormat="1" numFmtId="165"/><xf fontId="0" applyNumberFormat="1" numFmtId="166"/><xf fontId="2" applyFont="1"/></cellXfs><numFmts count="3"><numFmt numFmtId="164" formatCode="0"/><numFmt numFmtId="165" formatCode="dd/mm/yyyy hh:mm"/><numFmt numFmtId="166" formatCode="#,##0"/></numFmts></styleSheet>
      XML
    end

    def resumen_widths
      [10, 12, 16, 28, 14, 17, 17, 17, 14, 16, 11, 22, 14, 16, 16, 22, 14, 12, 12, 16, 14, 16, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 20, 22, 18]
    end

    def circuitos_widths
      [10, 12, 12, 12, 14, 22, 16, 26, 14, 10, 12, 24, 12, 16, 14, 14, 14, 14, 14]
    end

    def segmentos_widths
      [10, 12, 12, 11, 14, 22, 16, 30, 17, 17, 12, 14, 18, 20, 40]
    end

    def conciliacion_widths
      [10, 12, 16, 12, 14, 22, 14, 14, 14, 16, 14, 16, 14, 14, 16, 16, 16, 28]
    end
  end
end
