# frozen_string_literal: true

#
# 하나은행 거래내역 → Sure CSV 변환기
#
# 사용법:
#   ruby scripts/bank_exports/convert_hana.rb <거래내역.csv> [출력폴더]
#
# 대상 형식: 하나은행 웹/앱 '거래내역조회' 내보내기(엑셀을 CSV로 저장한 파일)
#   헤더: 거래일시, 구분, 적요, 출금액, 입금액, 잔액, 거래점
#   (파일 위에 계좌번호·잔액 등 여러 줄이 붙어 있어도 자동으로 건너뛴다)
#
# 매핑: date=거래일시, 출금액→음수, 입금액→양수, name=적요,
#       notes=구분 / 거래점, currency=KRW. 잔액은 반영하지 않는다.

require_relative "lib/sure_csv"

config = SureCSV::Config.new(
  bank: "하나은행",
  mode: :two_columns,
  header_keys: {
    date:    %w[거래일시 거래일자 거래일],
    out:     %w[출금액 출금(원) 출금],
    in:      %w[입금액 입금(원) 입금],
    name:    %w[적요 내용 보낸사람 받는사람],
    type:    %w[구분],
    branch:  %w[거래점 거래점명],
    balance: %w[잔액 잔액(원)]
  },
  required: %i[date out in],
  name_roles: %i[name],
  notes_roles: %i[type branch],
)

begin
  SureCSV.run_cli(ARGV, config)
rescue SureCSV::Error => e
  warn "오류: #{e.message}"
  exit 1
end
