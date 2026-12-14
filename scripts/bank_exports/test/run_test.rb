# frozen_string_literal: true

#
# 변환기 테스트 실행:
#   ruby scripts/bank_exports/test/run_test.rb
#
# 실제 금융 데이터는 사용하지 않는다. test/fixtures/ 아래의 합성 픽스처만 사용하며,
# 변환 결과는 임시 폴더에 쓴 뒤 지운다(output/을 건드리지 않는다).

require "csv"
require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"

require_relative "../lib/sure_csv"

# 로캘(LANG) 설정과 무관하게 UTF-8로 읽고 비교한다.
Encoding.default_external = Encoding::UTF_8
Encoding.default_internal = Encoding::UTF_8

SCRIPTS_DIR = File.expand_path("..", __dir__) # scripts/bank_exports
FIXTURES_DIR = File.join(SCRIPTS_DIR, "test", "fixtures")

# 변환기를 자식 프로세스로 실행한다. [stdout, stderr, status, 출력 파일 경로]
def run_converter(name, fixture, *args)
  input = File.join(FIXTURES_DIR, fixture)
  out_path = File.join(@tmp, fixture.sub(/\.[^.]+\z/, "") + "_sure.csv")
  out, err, status = Open3.capture3(
    RbConfig.ruby, File.join(SCRIPTS_DIR, "convert_#{name}.rb"), input, @tmp, *args
  )
  [ out, err, status, out_path ]
end

def read_output_rows(path)
  CSV.read(path).map { |row| row.map { |c| c.to_s.gsub("\r\n", "\n") } }
end

class SureCSVUnitTest < Minitest::Test
  def test_normalize_date_variants
    {
      "2026.10.08 05:00" => "10/08/2026",
      "2024.10.15 09:00:12" => "10/15/2024",
      "2024-08-12 19:51:10" => "08/12/2024",
      "2023.08.29" => "08/29/2023",
      "20260815" => "08/15/2026",
      "10/15/2026" => "10/15/2026",
      "26.10.08" => "10/08/2026",
      "44927" => "01/01/2023", # 엑셀 날짜 시리얼
      " 2024. 8. 2. " => "08/02/2024"
    }.each { |raw, expected| assert_equal expected, SureCSV.normalize_date(raw) }
  end

  def test_normalize_date_rejects_garbage
    [ "", "합계", "2023-13-01", "2023.02.30", "abc", "1234" ].each do |raw|
      assert_nil SureCSV.normalize_date(raw), "#{raw.inspect}은 nil이어야 한다"
    end
  end

  def test_parse_amount_variants
    {
      "1,000" => BigDecimal("1000"),
      "₩ 1,000" => BigDecimal("1000"),
      "(1,000)" => BigDecimal("-1000"),
      "1000-" => BigDecimal("-1000"),
      "-500" => BigDecimal("-500"),
      "1,000.50" => BigDecimal("1000.5"),
      "0" => BigDecimal("0")
    }.each { |raw, expected| assert_equal expected, SureCSV.parse_amount(raw) }

    [ "", "-", "abc", "2023-08-29" ].each do |raw|
      assert_nil SureCSV.parse_amount(raw), "#{raw.inspect}은 nil이어야 한다"
    end
  end

  def test_format_amount
    assert_equal "1000", SureCSV.format_amount(BigDecimal("1000"))
    assert_equal "-45.99", SureCSV.format_amount(BigDecimal("-45.99"))
    assert_equal "1000.1", SureCSV.format_amount(BigDecimal("1000.10"))
  end
end

class ConverterEndToEndTest < Minitest::Test
  def setup
    @tmp = Dir.mktmpdir("sure_csv_test")
  end

  def teardown
    FileUtils.remove_entry(@tmp)
  end

  def test_shinhan_bank
    _out, err, status, path = run_converter("shinhan", "shinhan_bank.csv")
    assert status.success?, "종료 코드 0이어야 한다. stderr: #{err}"
    assert_includes err, "4건 변환 완료"
    assert_equal [
      [ "date", "amount", "name", "currency", "category", "tags", "account", "notes" ],
      [ "08/29/2023", "-150000", "홍길동", "KRW", "", "", "", "" ],
      [ "08/29/2023", "200000", "회사", "KRW", "", "", "", "월급" ],
      [ "08/27/2023", "-10500", "지하철", "KRW", "", "", "", "" ],
      [ "08/20/2023", "-100000", "사람 1", "KRW", "", "", "", "카페" ]
    ], read_output_rows(path)
  end

  def test_shinhan_bank_cp949_tab_delimited
    _out, err, status, path = run_converter("shinhan", "shinhan_bank_cp949.csv")
    assert status.success?, "종료 코드 0이어야 한다. stderr: #{err}"
    assert_includes err, "2건 변환 완료"
    assert_equal [
      [ "date", "amount", "name", "currency", "category", "tags", "account", "notes" ],
      [ "09/01/2023", "-5000", "편의점", "KRW", "", "", "", "" ],
      [ "09/02/2023", "1000000", "회사", "KRW", "", "", "", "급여" ]
    ], read_output_rows(path)
  end

  def test_hana_bank
    _out, err, status, path = run_converter("hana", "hana_bank.csv")
    assert status.success?, "종료 코드 0이어야 한다. stderr: #{err}"
    assert_includes err, "3건 변환 완료"
    assert_equal [
      [ "date", "amount", "name", "currency", "category", "tags", "account", "notes" ],
      [ "08/12/2024", "200000", "홍길동", "KRW", "", "", "", "타행이체 / 테스트은행" ],
      [ "07/11/2024", "-100000", "홍길동", "KRW", "", "", "", "타행송금(국민은행) / 모바일뱅킹(스마트폰)" ],
      [ "08/12/2024", "12", "이자입금", "KRW", "", "", "", "이자 / 테스트은행" ]
    ], read_output_rows(path)
  end

  def test_kakaobank
    _out, err, status, path = run_converter("kakaobank", "kakaobank.csv")
    assert status.success?, "종료 코드 0이어야 한다. stderr: #{err}"
    assert_includes err, "3건 변환 완료"
    # 구분(입금/출금) 열로 부호를 정한다. '이자'처럼 방향이 없는 값은 금액 부호를 그대로 쓴다.
    assert_equal [
      [ "date", "amount", "name", "currency", "category", "tags", "account", "notes" ],
      [ "10/15/2024", "50000", "김철수", "KRW", "", "", "", "이체 / 월세보증금" ],
      [ "10/16/2024", "-4500", "스타벅스", "KRW", "", "", "", "체크결제" ],
      [ "10/17/2024", "1200", "이자", "KRW", "", "", "", "" ]
    ], read_output_rows(path)
  end

  def test_shinhan_card
    _out, err, status, path = run_converter("shinhan_card", "shinhan_card.csv")
    assert status.success?, "종료 코드 0이어야 한다. stderr: #{err}"
    assert_includes err, "3건 변환 완료"
    # 기본 지출은 음수, 매입구분에 '취소'가 있으면 환불(양수). '일시불'은 notes에서 생략.
    assert_equal [
      [ "date", "amount", "name", "currency", "category", "tags", "account", "notes" ],
      [ "10/08/2026", "-5000", "APPLE", "KRW", "", "", "", "" ],
      [ "09/20/2026", "-120000", "상점나", "KRW", "", "", "", "할부" ],
      [ "09/10/2026", "5000", "상점다", "KRW", "", "", "", "" ]
    ], read_output_rows(path)
  end

  def test_account_and_bom_options
    _out, err, status, path = run_converter("shinhan", "shinhan_bank.csv", "--account=모임통장", "--bom")
    assert status.success?, "종료 코드 0이어야 한다. stderr: #{err}"

    raw = File.binread(path)
    assert_equal "\xEF\xBB\xBF".b, raw.byteslice(0, 3), "BOM이 붙어야 한다"

    rows = read_output_rows(path)
    assert_equal "모임통장", rows[1][6], "account 열이 채워져야 한다"
  end

  def test_missing_header_fails_with_message
    bad = File.join(@tmp, "bad.csv")
    File.write(bad, "아무거나,없는,헤더\n1,2,3\n")

    out_path = File.join(@tmp, "bad_sure.csv")
    _out, err, status = Open3.capture3(
      RbConfig.ruby, File.join(SCRIPTS_DIR, "convert_shinhan.rb"), bad, @tmp
    )
    refute status.success?, "헤더가 없으면 실패해야 한다"
    assert_includes err, "헤더 행을 찾지 못했습니다"
    refute File.exist?(out_path), "실패 시 출력 파일이 없어야 한다"
  end

  def test_unknown_option_fails
    _out, err, status, = run_converter("shinhan", "shinhan_bank.csv", "--nope")
    refute status.success?, "모르는 옵션이면 실패해야 한다"
    assert_includes err, "알 수 없는 옵션"
  end
end
