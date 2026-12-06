-- 20261206_snack_drink_1000  (camtrip 프로젝트 ztxzqvnybiemgbhtrwiw 에 적용됨)
-- 새 4등 "음료 1잔 1,000원 할인" 5% 추가 (꽝 39 → 34에서 가져옴)
-- 등수 한 칸씩 밀기: 4등(음료 500원) → 5등, 5등(메뉴 500원) → 6등. 지금까지 뽑힌 기록도 같이 바꿈
update snack.prizes set sort = sort + 10;
update snack.prizes set tier = '6등' where tier = '5등';
update snack.prizes set tier = '5등' where tier = '4등';
update snack.draws  set tier = '6등' where tier = '5등';
update snack.draws  set tier = '5등' where tier = '4등';
insert into snack.prizes (tier, name, pct, items, sort) values ('4등','음료 1잔 1,000원 할인',5,null,4);
update snack.prizes set sort = case tier when '1등' then 1 when '2등' then 2 when '3등' then 3 when '4등' then 4
  when '5등' then 5 when '6등' then 6 when '황금' then 7 when '꽝' then 8 end;
update snack.prizes set pct = 34 where tier = '꽝';
-- 합계 100: 1+3+8+5+15+33+1+34
