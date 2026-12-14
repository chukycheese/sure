# frozen_string_literal: true

#
# 신한은행 거래내역 → Sure CSV 변환기
#
# 사용법:
#   ruby scripts/bank_exports/convert_shinhan.rb <거래내역.csv> [출력폴더]
#
# 대상 형식: 신한은행 웹/앱 '거래내역조회' 내보내기(엑셀을 CSV로 저장한 파일)
#   헤더: 거래일자, 거래시간, 적요, 출금(원), 입금(원), 내용, 잔액(원), 거래점
#   (파일 위에 계좌번호·조회기간 등 여러 줄이 붙어 있어도 자동으로 건너뛴다)
#
# 매핑: date=거래일자, 출금(원)→음수, 입금(원)→양수, name=내용(없으면 적요),
#       notes=적요, currency=KRW. 거래시간·잔액은 반영하지 않는다.

require_relative "lib/sure_csv"

config = SureCSV::Config.new(
  bank: "신한은행",
  mode: :two_columns,
  header_keys: {
    date:    %w[거래일자 거래일시 거래일],
    out:     %w[출금(원) 출금액 출금],
    in:      %w[입금(원) 입금액 입금],
    name:    %w[내용 보낸사람 받는사람],
    summary: %w[적요 내용],
    balance: %w[잔액(원) 잔액]
  },
  required: %i[date out in],
  name_roles: %i[name summary],
  notes_roles: %i[summary],
)

begin
  SureCSV.run_cli(ARGV, config)
rescue SureCSV::Error => e
  warn "오류: #{e.message}"
  exit 1
end
