# frozen_string_literal: true

#
# 신한카드 이용내역 → Sure CSV 변환기
#
# 사용법:
#   ruby scripts/bank_exports/convert_shinhan_card.rb <이용내역.csv> [출력폴더]
#
# 대상 형식: 신한카드 앱/홈페이지 '카드이용내역' 내보내기(엑셀을 CSV로 저장한 파일)
#   헤더: 거래일, 카드구분, 이용카드, 가맹점명, 업종, 승인번호, 금액, 매입구분, 이용구분, 거래통화
#
# 매핑: date=거래일, amount=금액(기본 지출=음수),
#       매입구분에 '취소'가 있으면 환불 → 양수,
#       name=가맹점명, notes=업종 / 이용구분(일시불은 생략), currency=KRW.
#       승인번호·카드번호는 반영하지 않는다.
#
# 주의: 내려받은 파일이 .xlsx면 먼저 CSV로 저장해야 한다. (README 참고)

require_relative "lib/sure_csv"

config = SureCSV::Config.new(
  bank: "신한카드",
  mode: :card_cancel,
  header_keys: {
    date:        %w[거래일 거래일시 이용일자 이용일시],
    merchant:    %w[가맹점명 가맹점],
    amount:      %w[금액 이용금액 거래금액],
    cancel:      %w[매입구분 취소구분 취소여부],
    installment: %w[이용구분 할부구분],
    category:    %w[업종]
  },
  required: %i[date amount cancel],
  name_roles: %i[merchant],
  notes_roles: %i[category installment],
  notes_drop: %w[일시불],
)

begin
  SureCSV.run_cli(ARGV, config)
rescue SureCSV::Error => e
  warn "오류: #{e.message}"
  exit 1
end
