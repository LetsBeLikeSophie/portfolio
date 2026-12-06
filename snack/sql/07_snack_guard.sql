-- 20261206_snack_guard  (camtrip 프로젝트 ztxzqvnybiemgbhtrwiw 에 적용됨)
-- 조작 막기
--  1) 같은 인터넷 주소(IP)에서 하루 뽑기 횟수 제한 (테스트 모드에선 안 걸림) → 폰인 척 계속 뽑기 막음
--  2) PIN 5번 틀리면 그 IP는 10분 잠금 → PIN 맞히기 막음
--  PIN 틀림은 예외(raise) 대신 {"error": ...}로 돌려줘요. raise 하면 틀린 횟수 기록까지 되돌려지기 때문.

alter table snack.settings add column if not exists draw_ip_limit int not null default 20;
alter table snack.draws add column if not exists ip text;
create index if not exists draws_ip_day_idx on snack.draws (ip, day);

create table if not exists snack.pin_guard (
  ip text primary key,
  fails int not null default 0,
  last_at timestamptz not null default now(),
  locked_until timestamptz
);
alter table snack.pin_guard enable row level security;
revoke all on snack.pin_guard from public, anon, authenticated;

-- 요청한 사람 IP (Supabase 앞단이 붙여주는 헤더)
create or replace function snack._ip() returns text language plpgsql stable set search_path = ''
as $$
declare h json;
begin
  h := nullif(current_setting('request.headers', true), '')::json;
  return nullif(trim(coalesce(h->>'cf-connecting-ip', h->>'x-real-ip', split_part(h->>'x-forwarded-for', ',', 1))), '');
exception when others then return null;
end $$;

-- PIN 확인 + 틀린 횟수 기록. 'admin' | 'staff' | 'locked' | null(틀림)
create or replace function snack._pin_gate(p_pin text) returns text language plpgsql security definer set search_path = ''
as $$
declare v_ip text := coalesce(snack._ip(), '?'); v_g snack.pin_guard; v_role text; v_fails int;
begin
  select * into v_g from snack.pin_guard where ip = v_ip;
  if found and v_g.locked_until > now() then return 'locked'; end if;
  v_role := snack._pin_role(p_pin);
  if v_role is not null then
    delete from snack.pin_guard where ip = v_ip;
    return v_role;
  end if;
  v_fails := case when v_g.ip is null or v_g.last_at < now() - interval '10 minutes' then 1 else v_g.fails + 1 end;
  insert into snack.pin_guard(ip, fails, last_at, locked_until)
  values (v_ip, v_fails, now(), case when v_fails >= 5 then now() + interval '10 minutes' end)
  on conflict (ip) do update set fails = excluded.fails, last_at = excluded.last_at, locked_until = excluded.locked_until;
  return null;
end $$;

create or replace function snack._pin_msg(p_role text) returns text language sql immutable set search_path = ''
as $$ select case when p_role = 'locked' then '여러 번 틀려서 잠겼어요. 10분 뒤에 다시 해주세요' else 'PIN이 틀렸어요' end $$;

-- 뽑기: IP 하루 제한
create or replace function snack.gacha_draw(p_device text)
returns json language plpgsql security definer set search_path = ''
as $$
declare
  v_today date := snack._today();
  v_test boolean; v_lim int;
  v_ip text := snack._ip();
  v_ex snack.draws; v_p snack.prizes; v_r numeric; v_item text; v_code text; v_row snack.draws;
  v_alpha text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
begin
  if p_device is null or length(p_device) > 80 then raise exception 'bad device'; end if;
  select test_mode, draw_ip_limit into v_test, v_lim from snack.settings where id = 1;

  if not v_test then
    select * into v_ex from snack.draws where device = p_device and day = v_today order by id limit 1;
    if found then
      return json_build_object('day',v_ex.day,'tier',v_ex.tier,'prize',v_ex.prize,'item',v_ex.item,'code',v_ex.code,'used',v_ex.used,'already',true);
    end if;
    if v_ip is not null and (select count(*) from snack.draws where ip = v_ip and day = v_today) >= v_lim then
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
  insert into snack.draws(day, device, tier, prize, item, code, ip)
  values (v_today, p_device, v_p.tier, replace(v_p.name, '{item}', coalesce(v_item,'')), v_item, v_code, v_ip)
  returning * into v_row;
  return json_build_object('day',v_row.day,'tier',v_row.tier,'prize',v_row.prize,'item',v_row.item,'code',v_row.code,'used',false);
end $$;

create or replace function snack.gacha_redeem(p_code text, p_pin text)
returns json language plpgsql security definer set search_path = ''
as $$
declare v_d snack.draws; v_role text := snack._pin_gate(p_pin);
begin
  if v_role is null or v_role = 'locked' then return json_build_object('ok',false,'reason',snack._pin_msg(v_role)); end if;
  select * into v_d from snack.draws where code = upper(p_code) for update;
  if not found then return json_build_object('ok',false,'reason','쿠폰을 찾을 수 없어요'); end if;
  if v_d.tier in ('꽝','황금') then return json_build_object('ok',false,'reason','쓸 수 있는 쿠폰이 아니에요'); end if;
  if v_d.used then return json_build_object('ok',false,'reason','이미 쓴 쿠폰이에요'); end if;
  if v_d.day <> snack._today() then return json_build_object('ok',false,'reason','오늘 뽑은 쿠폰만 쓸 수 있어요'); end if;
  update snack.draws set used = true, used_at = now() where id = v_d.id;
  return json_build_object('ok',true);
end $$;

create or replace function snack.gacha_set_stock(p_n integer, p_pin text)
returns json language plpgsql security definer set search_path = ''
as $$
declare v_role text := snack._pin_gate(p_pin);
begin
  if v_role is null or v_role = 'locked' then return json_build_object('error',snack._pin_msg(v_role)); end if;
  update snack.settings set stock_n = greatest(0, p_n), stock_day = snack._today() where id = 1;
  return json_build_object('ok',true);
end $$;

create or replace function snack.gacha_open(p_pin text)
returns json language plpgsql volatile security definer set search_path = ''
as $$
declare v_role text := snack._pin_gate(p_pin);
begin
  if v_role is null or v_role = 'locked' then return json_build_object('error',snack._pin_msg(v_role)); end if;
  return json_build_object('role', v_role,
    'rows', coalesce((select json_agg(r order by r.id desc) from (
        select id, tier, prize, code, created_at from snack.draws
        where day = snack._today() and not used and tier not in ('꽝','황금')) r), '[]'::json));
end $$;

create or replace function snack.gacha_lookup(p_code text, p_pin text)
returns json language plpgsql volatile security definer set search_path = ''
as $$
declare v_d snack.draws; v_role text := snack._pin_gate(p_pin);
begin
  if v_role is null or v_role = 'locked' then return json_build_object('error',snack._pin_msg(v_role)); end if;
  select * into v_d from snack.draws where code = upper(trim(p_code));
  if not found then return json_build_object('found',false); end if;
  return json_build_object('found',true,'day',v_d.day,'tier',v_d.tier,'prize',v_d.prize,'code',v_d.code,
    'used',v_d.used,'used_at',v_d.used_at,'created_at',v_d.created_at,'today',v_d.day = snack._today());
end $$;

create or replace function snack.gacha_history(p_pin text, p_from date, p_to date)
returns json language plpgsql volatile security definer set search_path = ''
as $$
declare v json; v_role text := snack._pin_gate(p_pin);
begin
  if v_role is null or v_role = 'locked' then return json_build_object('error',snack._pin_msg(v_role)); end if;
  if v_role <> 'admin' then return json_build_object('error','사장님 PIN만 볼 수 있어요'); end if;
  select json_build_object(
    'prizes', (select json_agg(json_build_object('tier',tier,'name',name,'pct',pct) order by sort) from snack.prizes),
    'rows', coalesce((select json_agg(r order by r.id desc) from (
        select id, day, tier, prize, code, used, used_at, created_at
        from snack.draws
        where day between coalesce(p_from, '2000-01-01') and coalesce(p_to, '2999-12-31')
        order by id desc limit 2000) r), '[]'::json)
  ) into v;
  return v;
end $$;

create or replace function snack.gacha_stats(p_pin text)
returns json language plpgsql volatile security definer set search_path = ''
as $$
declare v json; v_role text := snack._pin_gate(p_pin);
begin
  if v_role is null or v_role = 'locked' then return json_build_object('error',snack._pin_msg(v_role)); end if;
  if v_role <> 'admin' then return json_build_object('error','사장님 PIN만 볼 수 있어요'); end if;
  with dv as (
    select day, count(*) visitors, count(*) filter (where source='qr') qr from snack.visits group by day
  ), dd as (
    select day, count(*) draws, count(distinct device) players,
           count(*) filter (where tier not in ('꽝','황금')) wins, count(*) filter (where used) used
    from snack.draws group by day
  ), days as (
    select coalesce(dv.day, dd.day) as day,
           coalesce(visitors,0) visitors, coalesce(qr,0) qr, coalesce(players,0) players,
           coalesce(draws,0) draws, coalesce(wins,0) wins, coalesce(used,0) used
    from dv full join dd on dv.day = dd.day
  )
  select json_build_object(
    'total_visitors', (select count(distinct device) from snack.visits),
    'total', json_build_object(
       'visits', (select coalesce(sum(visitors),0) from days),
       'qr', (select coalesce(sum(qr),0) from days),
       'players', (select coalesce(sum(players),0) from days),
       'draws', (select coalesce(sum(draws),0) from days),
       'wins', (select coalesce(sum(wins),0) from days),
       'used', (select coalesce(sum(used),0) from days)),
    'days', coalesce((select json_agg(days order by day desc) from days), '[]'::json),
    'prizes', (select json_agg(json_build_object('tier',p.tier,'prize',p.name,
                 'drawn',(select count(*) from snack.draws d where d.tier=p.tier),
                 'used',(select count(*) from snack.draws d where d.tier=p.tier and d.used)) order by p.sort)
               from snack.prizes p)
  ) into v;
  return v;
end $$;

-- public 입구 중 stable로 만든 것들은 volatile로 (안에서 기록을 쓰니까)
create or replace function public.snack_open(p_pin text)
returns json language sql volatile security invoker set search_path = ''
as $$ select snack.gacha_open(p_pin) $$;
create or replace function public.snack_lookup(p_code text, p_pin text)
returns json language sql volatile security invoker set search_path = ''
as $$ select snack.gacha_lookup(p_code, p_pin) $$;
create or replace function public.snack_history(p_pin text, p_from date default null, p_to date default null)
returns json language sql volatile security invoker set search_path = ''
as $$ select snack.gacha_history(p_pin, p_from, p_to) $$;
create or replace function public.snack_stats(p_pin text)
returns json language sql volatile security invoker set search_path = ''
as $$ select snack.gacha_stats(p_pin) $$;

revoke all on function snack._ip(), snack._pin_gate(text), snack._pin_msg(text) from public, anon, authenticated;

notify pgrst, 'reload schema';
