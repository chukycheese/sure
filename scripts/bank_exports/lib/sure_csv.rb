# frozen_string_literal: true

require "csv"
require "date"
require "fileutils"
require "bigdecimal"
require "bigdecimal/util"

# Sure가 읽는 CSV 템플릿 출력 + 한국 은행/카드사 내보내기 파일 파싱 공통 로직.
#
# 출력 형식(열 순서 고정): date,amount,name,currency,category,tags,account,notes
# - 날짜: MM/DD/YYYY
# - 부호: 출금(지출) 음수, 입금(수입) 양수
# - tags: 파이프(|) 구분
#
# 각 convert_*.rb 스크립트는 이 모듈에 변환기 설정(Config)만 넘기고
# 실제 읽기/파싱/정규화/쓰기는 여기서 처리한다.
module SureCSV
  HEADERS = %w[date amount name currency category tags account notes].freeze

  # 복구 불가한 문제(헤더 없음, 인코딩 판별 실패 등). 사용자에게 보여줄 메시지를 담는다.
  class Error < StandardError; end

  Options = Struct.new(:input, :output_dir, :account, :bom, keyword_init: true)

  # 변환기 설정. convert_*.rb 파일 하나가 Config 하나.
  #
  # - bank: 표시용 기관 이름 (예: "신한은행")
  # - mode: 금액 부호를 정하는 방식
  #     :two_columns   출금/입금 열이 분리된 은행 형식 (신한은행, 하나은행)
  #     :signed_column 금액 열 하나 + 입금/출금 구분 열 (카카오뱅크)
  #     :card_cancel   카드 이용내역. 매입구분에 '취소'가 있으면 환불(양수) (신한카드)
  # - header_keys: {역할 => [헤더 후보 이름, ...]} (앞쪽이 우선)
  # - required: 반드시 있어야 하는 열 역할
  # - name_roles: 거래 상대(이름) 후보 열 역할. 앞에서부터 빈 값이 아닌 첫 열.
  # - notes_roles: notes에 합칠 열 역할
  # - notes_drop: notes에서 제외할 값 (예: 카드 '일시불')
  Config = Struct.new(
    :bank, :mode, :header_keys, :required, :name_roles, :notes_roles, :notes_drop,
    keyword_init: true
  )

  module_function

  # ===== CLI =====

  USAGE = <<~TEXT
    사용법: ruby scripts/bank_exports/convert_<기관>.rb <거래내역파일> [출력폴더]

    옵션:
      --account=이름    결과 CSV의 account 열을 지정한 이름으로 채운다
      --bom             출력 CSV에 UTF-8 BOM 추가 (Excel에서 바로 열 때)
  TEXT

  # 공통 인자 파싱: <input> [output-dir] [--account=이름] [--bom]
  def parse_args(argv)
    options = Options.new(output_dir: "output", account: nil, bom: false, input: nil)
    positional = []
    argv.each do |arg|
      case arg
      when "--bom" then options.bom = true
      when "--help", "-h" then puts USAGE; exit 0
      when /\A--account=(.+)\z/ then options.account = utf8_arg(Regexp.last_match(1))
      when /\A--/ then raise Error, "알 수 없는 옵션: #{arg}\n\n#{USAGE}"
      else positional << arg
      end
    end
    raise Error, "입력 파일을 지정하세요.\n\n#{USAGE}" if positional.empty?
    raise Error, "인자가 너무 많습니다.\n\n#{USAGE}" if positional.size > 2

    options.input = positional[0]
    options.output_dir = positional[1] if positional[1]
    raise Error, "입력 파일이 없습니다: #{options.input}" unless File.file?(options.input)

    options
  end

  # 변환 실행: 설정(config)대로 파일을 읽고, 각 행을 Sure CSV로 바꿔 저장한다.
  # 성공하면 출력 경로를 반환한다.
  def run_cli(argv, config)
    options = parse_args(argv)
    out_rows, skipped = convert_rows(options.input, config, account: options.account)
    path = output_path(options)
    write(path, out_rows, bom: options.bom)
    warn "[#{config.bank}] #{out_rows.size}건 변환 완료 (건너뜀 #{skipped}건) → #{path}"
    path
  end

  def output_path(options)
    base = File.basename(options.input, ".*")
    FileUtils.mkdir_p(options.output_dir)
    File.join(options.output_dir, "#{base}_sure.csv")
  end

  # 커맨드라인 인자(한글)를 UTF-8로 통일한다. 로캘에 따라 US-ASCII/CP949로 태그될 수 있다.
  def utf8_arg(s)
    s = s.dup.force_encoding(Encoding::UTF_8)
    return s if s.valid_encoding?

    s.force_encoding(Encoding::CP949).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
  end

  # ===== 변환 엔진 =====

  # 파일 한 개를 변환해 Sure CSV 행 배열을 만든다. [행들, 건너뛴 행 수]
  def convert_rows(input, config, account: nil)
    rows = read_table(input)
    cols, data_rows = resolve_columns(rows, config)

    out_rows = []
    skipped = 0
    data_rows.each_with_index do |row, i|
      line_no = i + 1 # 헤더 다음 줄부터 1행
      tx = build_transaction(row, cols, config, account: account)
      if tx
        out_rows << tx
      else
        skipped += 1
      end
    rescue StandardError => e
      raise Error, "#{config.bank} #{line_no}행 처리 중 오류: #{e.message}"
    end
    [ out_rows, skipped ]
  end

  # 헤더 행을 찾고 각 역할의 열 번호를 확정한다. [열 번호 맵, 데이터 행들]
  def resolve_columns(rows, config)
    header_idx = find_header(rows, config.header_keys)
    unless header_idx
      raise Error,
            "#{config.bank} 헤더 행을 찾지 못했습니다. " \
            "#{config.header_keys.values.flatten.uniq.first(6).join(', ')} 등의 열이 있는지 확인하세요."
    end

    header = rows[header_idx]
    cols = {}
    config.required.each do |role|
      idx = column_index(header, config.header_keys[role])
      unless idx
        raise Error,
              "#{config.bank} 필수 열을 찾지 못했습니다: #{role} " \
              "(후보: #{config.header_keys[role].join(', ')})"
      end

      cols[role] = idx
    end
    (config.header_keys.keys - config.required).each do |role|
      cols[role] = column_index(header, config.header_keys[role])
    end

    # 입금/출금 구분 열이 여러 후보로 애매할 때는 실제 데이터 값으로 검증한다.
    if config.mode == :signed_column
      cols[:direction], cols[:direction_confident] =
        pick_direction_column(rows[(header_idx + 1)..].first(10), header, config.header_keys[:direction])
    end

    [ cols, rows[(header_idx + 1)..] || [] ]
  end

  # 한 행 → Sure CSV 행(HEADERS 순서 배열). 거래가 아니면 nil.
  def build_transaction(row, cols, config, account:)
    raw_amount =
      case config.mode
      when :two_columns then two_column_amount(row, cols)
      when :signed_column then signed_column_amount(row, cols)
      when :card_cancel then card_cancel_amount(row, cols)
      else raise Error, "알 수 없는 변환 모드: #{config.mode}"
      end
    return nil if raw_amount.nil? # 금액 없는 행(빈 줄, 합계 등)은 조용히 건너뛴다

    date = normalize_date(cell(row, cols[:date]))
    unless date
      warn "[#{config.bank}] 경고: 날짜를 해석할 수 없어 건너뜁니다 (#{cell(row, cols[:date]).inspect})"
      return nil
    end

    name = pick_name(row, cols, config)
    notes = build_notes(row, cols, config, name)

    build_row(
      date: date,
      amount: raw_amount,
      name: name,
      notes: notes,
      account: account,
      currency: "KRW"
    )
  end

  # 출금/입금 열이 분리된 형식. 둘 다 0(또는 비어 있음)이면 거래가 아닌 행(nil).
  # 출금 열에 음수로 적힌 값이 와도 출금이므로 부호를 절댓값으로 통일한다.
  def two_column_amount(row, cols)
    out = parse_amount(cell(row, cols[:out]))
    inc = parse_amount(cell(row, cols[:in]))
    if out && inc && !out.zero? && !inc.zero?
      warn "경고: 출금과 입금이 동시에 있는 행은 건너뜁니다"
      return nil
    end

    return -out.abs if out && !out.zero?
    return inc.abs if inc && !inc.zero?

    nil
  end

  # 금액 열 하나 + 입금/출금 구분 열 형식.
  # 구분 열을 신뢰할 수 있으면 그 값으로 부호를 정하고, 아니면 금액 자체의 부호를 쓴다.
  def signed_column_amount(row, cols)
    amount = parse_amount(cell(row, cols[:amount]))
    return nil if amount.nil? || amount.zero?

    dir = cell(row, cols[:direction]) if cols[:direction]
    return amount unless cols[:direction_confident] && dir

    if dir.include?("출금")
      -amount.abs
    elsif dir.include?("입금")
      amount.abs
    else
      amount
    end
  end

  # 카드 이용내역: 금액은 항상 지출(음수). 매입구분에 '취소'가 있으면 환불(양수).
  def card_cancel_amount(row, cols)
    amount = parse_amount(cell(row, cols[:amount]))
    return nil if amount.nil? || amount.zero?

    cancelled = cell(row, cols[:cancel]).include?("취소")
    return amount.abs if cancelled

    # 이미 음수로 적힌 행(일부 내보내기 형식)은 그대로 둔다.
    amount.negative? ? amount : -amount
  end

  def pick_name(row, cols, config)
    Array(config.name_roles).filter_map { |role| cell(row, cols[role]) unless cols[role].nil? }
                            .find { |v| !v.empty? } || ""
  end

  def build_notes(row, cols, config, name)
    parts = Array(config.notes_roles).filter_map do |role|
      next if cols[role].nil?

      v = cell(row, cols[role])
      next if v.empty? || v == name || Array(config.notes_drop).include?(v)

      v
    end
    parts.join(" / ")
  end

  def cell(row, idx)
    return "" if idx.nil? || row[idx].nil?

    row[idx].to_s.strip
  end

  # ===== 표(테이블) 읽기 =====

  # 파일을 문자열로 읽는다. UTF-8(BOM 포함) 우선, 안 되면 CP949(EUC-KR).
  # Excel '유니코드 텍스트' 저장 형식(UTF-16LE BOM + 탭)도 지원한다.
  def read_text(path)
    data = File.binread(path)
    if data.start_with?("\xEF\xBB\xBF".b) # UTF-8 BOM
      data.byteslice(3..).force_encoding(Encoding::UTF_8)
    elsif data.start_with?("\xFF\xFE".b) # UTF-16LE BOM
      data.byteslice(2..).force_encoding(Encoding::UTF_16LE)
          .encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    elsif data.start_with?("\xFE\xFF".b) # UTF-16BE BOM
      data.byteslice(2..).force_encoding(Encoding::UTF_16BE)
          .encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    else
      text = data.force_encoding(Encoding::UTF_8)
      return text if text.valid_encoding?

      text = data.force_encoding(Encoding::CP949)
      return text.encode(Encoding::UTF_8) if text.valid_encoding?

      raise Error, "파일 인코딩을 판별할 수 없습니다 (UTF-8/CP949 모두 실패): #{path}"
    end
  end

  # 처음 몇 줄에서 쉼표/탭/세미콜론 중 가장 많이 쓰인 구분자를 고른다.
  def detect_delimiter(text)
    sample = text.lines.first(10).join
    counts = { "," => sample.count(","), "\t" => sample.count("\t"), ";" => sample.count(";") }
    delim, count = counts.max_by { |_, n| n }
    count.zero? ? "," : delim
  end

  # 내보내기 파일을 행 배열(각 셀은 trim된 문자열)로 읽는다.
  def read_table(path)
    text = read_text(path)
    delim = detect_delimiter(text)
    CSV.parse(text, col_sep: delim)
       .map { |row| Array(row).map { |c| c&.strip } }
  rescue CSV::MalformedCSVError => e
    raise Error, "CSV 파싱 실패: #{e.message}"
  end

  # ===== 헤더 탐지 =====

  # 처음 scan_rows 행 안에서 헤더 역할 후보를 가장 많이 맞추는 행을 헤더로 본다.
  # 은행 내보내기 파일은 위에 계좌 정보 등 여러 줄을 붙여 내주므로 위치가 아닌 내용으로 찾는다.
  def find_header(rows, keys, scan_rows: 20)
    best_idx = nil
    best_score = 0
    rows.first(scan_rows).each_with_index do |row, i|
      score = keys.values.count { |cands| !column_index(row, cands).nil? }
      if score > best_score
        best_idx = i
        best_score = score
      end
    end
    best_idx
  end

  # 헤더 행에서 candidates(우선순위 나열)에 매칭되는 첫 열 번호. 없으면 nil.
  # 1차: 공백 제거·NFC 정규화 후 완전 일치 → 2차: 포함 관계.
  def column_index(header_row, candidates)
    norm = header_row.map { |c| normalize_header(c) }
    candidates.each do |cand|
      c = normalize_header(cand)
      idx = norm.index(c)
      return idx unless idx.nil?
    end
    candidates.each do |cand|
      c = normalize_header(cand)
      idx = norm.index { |h| header_like?(h, c) }
      return idx unless idx.nil?
    end
    nil
  end

  def header_like?(header, candidate)
    return false if header.empty?

    header.include?(candidate) || (candidate.include?(header) && header.length >= 2)
  end

  def normalize_header(cell)
    cell.to_s.gsub(/\s+/, "").unicode_normalize(:nfc)
  end

  # 카카오뱅크처럼 '구분' 비슷한 열이 둘 이상일 때, 실제 데이터 값이
  # 입금/출금을 담고 있는 열을 고른다. [열 번호 또는 nil, 신뢰 여부]
  def pick_direction_column(sample_rows, header, candidates)
    candidates.each do |cand|
      idx = column_index(header, [ cand ])
      next if idx.nil?

      values = sample_rows.filter_map { |row| cell(row, idx) unless cell(row, idx).empty? }
      return [ idx, true ] if values.any? { |v| v.include?("입금") || v.include?("출금") }
    end
    [ candidates.any? ? column_index(header, candidates) : nil, false ]
  end

  # ===== 값 정규화 =====

  # 다양한 날짜 표기를 MM/DD/YYYY로 통일. 해석 실패 시 nil.
  # 지원: 2026.10.08 05:00 / 2024-08-12 19:51:10 / 2023.08.29 /
  #      20260815 / 10/15/2026 / 26.10.08 / 엑셀 날짜 시리얼(5자리)
  def normalize_date(raw)
    s = raw.to_s.strip
    return nil if s.empty?

    if (m = s.match(/\A(\d{4})\s*[.\/\-]\s*(\d{1,2})\s*[.\/\-]\s*(\d{1,2})/))
      return format_date(m[1].to_i, m[2].to_i, m[3].to_i)
    end
    if (m = s.match(/\A(\d{1,2})\s*\/\s*(\d{1,2})\s*\/\s*(\d{4})\z/)) # MM/DD/YYYY
      return format_date(m[3].to_i, m[1].to_i, m[2].to_i)
    end
    if (m = s.match(/\A(\d{2})\s*[.\-]\s*(\d{1,2})\s*[.\-]\s*(\d{1,2})\z/)) # 26.10.08
      return format_date(2000 + m[1].to_i, m[2].to_i, m[3].to_i)
    end
    if (m = s.match(/\A(\d{8})\z/)) # 20260815
      return format_date(m[1][0, 4].to_i, m[1][4, 2].to_i, m[1][6, 2].to_i)
    end
    if (m = s.match(/\A(\d{5})\z/)) && (30_000..60_000).cover?(m[1].to_i) # 엑셀 시리얼
      d = Date.new(1899, 12, 30) + m[1].to_i
      return format_date(d.year, d.month, d.day)
    end
    nil
  end

  def format_date(y, mo, d)
    return nil unless Date.valid_date?(y, mo, d)

    format("%02d/%02d/%04d", mo, d, y)
  end

  # 금액 셀 → BigDecimal. 천단위 쉼표, ₩/공백 제거, 괄호·뒤마이너스는 음수.
  # 빈 값, '-', 숫자가 아닌 값은 nil. 0은 그대로 0(호출부에서 거래 없음 처리).
  def parse_amount(raw)
    s = raw.to_s.strip
    return nil if s.empty? || s == "-"

    negative = false
    if s.start_with?("(") && s.end_with?(")")
      negative = true
      s = s[1..-2]
    end
    negative = true if s.end_with?("-") && !s.start_with?("-") # 1000- 형태
    s = s.gsub(/[\s,₩]/, "").delete_suffix("-").delete_prefix("+")
    return nil unless s.match?(/\A-?\d+(\.\d+)?\z/)

    value = s.to_d
    negative ? -value : value
  end

  # BigDecimal → CSV 표기. 정수면 소수점 없이 ("1000"), 아니면 소수 유지 ("-45.99").
  def format_amount(value)
    s = value.round(2).to_s("F")
    s = s.sub(/\.0\z/, "")
    s.sub(/(\.\d*[1-9])0+\z/, "\\1")
  end

  # Sure 템플릿 한 행(HEADERS 순서 배열).
  def build_row(date:, amount:, name: nil, notes: nil, tags: nil, account: nil,
                currency: "KRW", category: nil)
    tags_str = Array(tags).reject { |t| t.nil? || t.to_s.strip.empty? }.join("|")
    [
      date,
      format_amount(amount),
      name.to_s.strip,
      currency.to_s.strip,
      category.to_s.strip,
      tags_str,
      account.to_s.strip,
      notes.to_s.strip
    ]
  end

  # ===== 쓰기 =====

  # rows: HEADERS 순서 배열들. bom: true면 UTF-8 BOM 추가(Excel에서 열 때).
  def write(path, rows, bom: false)
    csv = CSV.generate do |csv|
      csv << HEADERS
      rows.each { |row| csv << row }
    end
    data = bom ? "\xEF\xBB\xBF".b + csv.b : csv.b
    File.binwrite(path, data)
  end
end
