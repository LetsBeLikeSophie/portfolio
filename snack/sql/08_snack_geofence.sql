-- 20261210_snack_geofence  (camtrip 프로젝트 ztxzqvnybiemgbhtrwiw 에 적용됨)
-- 가게 근처에서만 뽑기
--  · 폰이 위치를 보내고(손님이 허용해야 함), 서버가 가게와의 거리를 재서 멀면 막아요
--  · 위치 자체는 저장 안 하고, 거리(m)만 기록해요
--  · 테스트 모드에선 안 막아요
--  · 이미 오늘 뽑은 폰은 위치 없이도 오늘 쿠폰을 다시 보여줘요

alter table snack.settings add column if not exists shop_lat double precision not null default 37.3418279;
alter table snack.settings add column if not exists shop_lng double precision not null default 127.9538809;
alter table snack.settings add column if not exists geo_radius_m int not null default 300;
alter table snack.draws add column if not exists dist_m int;

create or replace function snack._dist_m(lat1 float8, lng1 float8, lat2 float8, lng2 float8)
returns float8 language sql immutable set search_path = ''
as $$
  select 2 * 6371000 * asin(sqrt(
    power(sin(radians(lat2 - lat1) / 2), 2) +
    cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2)))
$$;

create or replace function snack.gacha_draw(p_device text, p_lat float8, p_lng float8, p_acc float8)
returns json language plpgsql security definer set search_path = ''
as $$
declare
  v_today date := snack._today();
  v_s snack.settings;
  v_ip text := snack._ip();
  v_dist float8;
  v_ex snack.draws; v_p snack.prizes; v_r numeric; v_item text; v_code text; v_row snack.draws;
  v_alpha text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
begin
  if p_device is null or length(p_device) > 80 then raise exception 'bad device'; end if;
  select * into v_s from snack.settings where id = 1;

  if not v_s.test_mode then
    select * into v_ex from snack.draws where device = p_device and day = v_today order by id limit 1;
    if found then
      return json_build_object('day',v_ex.day,'tier',v_ex.tier,'prize',v_ex.prize,'item',v_ex.item,'code',v_ex.code,'used',v_ex.used,'already',true);
    end if;
  end if;

  if p_lat is null or p_lng is null then
    return json_build_object('error','가게 근처에서 위치를 켜고 뽑아주세요', 'geo','need');
  end if;
  v_dist := snack._dist_m(v_s.shop_lat, v_s.shop_lng, p_lat, p_lng);

  if not v_s.test_mode then
    -- 실내 GPS 오차를 조금 봐줘요 (최대 200m)
    if v_dist - least(coalesce(p_acc, 0), 200) > v_s.geo_radius_m then
      return json_build_object('error','가게 근처에서만 뽑을 수 있어요', 'geo','far');
    end if;
    if v_ip is not null and (select count(*) from snack.draws where ip = v_ip and day = v_today) >= v_s.draw_ip_limit then
      return json_build_object('error','오늘은 여기서 더 뽑을 수 없어요');
    end if;
  end if;

  v_r := random() * (select sum(pct) from snack.prizes);
  for v_p in select * from snack.prizes order by sort loop
    exit when v_r < v_p.pct;
    v_r := v_r - v_p.pct;
  end loop;
  if v_p.items is not null and array_length(v_p.items,1) > 0 then
    v_item := v_p.items[1 + floor(random() * array_length(v_p.items,1))::int];
  end if;
  loop
    v_code := (select string_agg(substr(v_alpha, 1 + floor(random()*32)::int, 1), '') from generate_series(1,6));
    exit when not exists (select 1 from snack.draws where code = v_code);
  end loop;
  insert into snack.draws(day, device, tier, prize, item, code, ip, dist_m)
  values (v_today, p_device, v_p.tier, replace(v_p.name, '{item}', coalesce(v_item,'')), v_item, v_code, v_ip, round(v_dist))
  returning * into v_row;
  return json_build_object('day',v_row.day,'tier',v_row.tier,'prize',v_row.prize,'item',v_row.item,'code',v_row.code,'used',false);
end $$;

create or replace function public.snack_draw(p_device text, p_lat float8 default null, p_lng float8 default null, p_acc float8 default null)
returns json language sql security invoker set search_path = ''
as $$ select snack.gacha_draw(p_device, p_lat, p_lng, p_acc) $$;

-- 위치 없이 뽑던 옛 입구는 없앰
drop function if exists public.snack_draw(text);
drop function if exists snack.gacha_draw(text);

revoke all on function snack._dist_m(float8,float8,float8,float8) from public, anon, authenticated;
revoke all on function snack.gacha_draw(text,float8,float8,float8), public.snack_draw(text,float8,float8,float8) from public;
grant execute on function snack.gacha_draw(text,float8,float8,float8), public.snack_draw(text,float8,float8,float8) to anon, authenticated;

notify pgrst, 'reload schema';
