# frozen_string_literal: true

#
# 카카오뱅크 거래내역 → Sure CSV 변환기
#
# 사용법:
#   ruby scripts/bank_exports/convert_kakaobank.rb <거래내역.csv> [출력폴더]
#
# 대상 형식: 카카오뱅크 앱 '거래내역 엑셀 내려받기' 파일(비밀번호 걸린 .xlsx)을
#   비밀번호를 입력해 열고 CSV로 저장한 파일
#   헤더: 거래일시, 구분, 거래금액, 거래 후 잔액, 거래구분, 내용, 메모
#   (헤더가 10줄 안팎에 있어도 자동으로 찾는다)
#
# 매핑: date=거래일시, 구분(입금/출금)으로 부호 결정, amount=거래금액,
#       name=내용, notes=거래구분 / 메모, currency=KRW. 잔액은 반영하지 않는다.
#
# 주의: 카카오뱅크 앱에서 내려받은 엑셀은 비밀번호가 걸려 있어 그대로는 읽을 수 없다.
#       엑셀/Numbers/구글 시트에서 파일을 열고 CSV로 내려받은 뒤 실행한다. (README 참고)

require_relative "lib/sure_csv"

config = SureCSV::Config.new(
  bank: "카카오뱅크",
  mode: :signed_column,
  header_keys: {
    date:      %w[거래일시 거래일자 거래일],
    amount:    %w[거래금액 금액],
    direction: %w[구분 입금구분 출입구분 거래구분],
    name:      %w[내용 표시내용 보낸사람 받는사람],
    type:      %w[거래구분],
    memo:      %w[메모 나의메모],
    balance:   %w[거래후잔액 거래 후 잔액 잔액]
  },
  required: %i[date amount direction],
  name_roles: %i[name],
  notes_roles: %i[type memo],
)

begin
  SureCSV.run_cli(ARGV, config)
rescue SureCSV::Error => e
  warn "오류: #{e.message}"
  exit 1
end
