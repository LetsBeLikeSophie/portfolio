-- 20261201_snack_staff_open  (camtrip 프로젝트 ztxzqvnybiemgbhtrwiw 에 적용됨)
-- 가게 화면 하나로: 직원 PIN도 들어와서 "오늘 안 쓴 쿠폰"과 번호 찾기를 써요. 통계·이력은 사장님 PIN만.

-- PIN 역할 + 오늘 안 쓴 당첨 쿠폰 (꽝·황금 제외)
create function snack.gacha_open(p_pin text)
returns json language plpgsql stable security definer set search_path = ''
as $$
declare v_role text := snack._pin_role(p_pin);
begin
  if v_role is null then raise exception 'PIN이 틀렸어요'; end if;
  return json_build_object('role', v_role,
    'rows', coalesce((select json_agg(r order by r.id desc) from (
        select id, tier, prize, code, created_at from snack.draws
        where day = snack._today() and not used and tier not in ('꽝','황금')) r), '[]'::json));
end $$;

-- 번호 찾기는 직원도
create or replace function snack.gacha_lookup(p_code text, p_pin text)
returns json language plpgsql stable security definer set search_path = ''
as $$
declare v_d snack.draws;
begin
  if snack._pin_role(p_pin) is null then raise exception 'PIN이 틀렸어요'; end if;
  select * into v_d from snack.draws where code = upper(trim(p_code));
  if not found then return json_build_object('found',false); end if;
  return json_build_object('found',true,'day',v_d.day,'tier',v_d.tier,'prize',v_d.prize,'code',v_d.code,
    'used',v_d.used,'used_at',v_d.used_at,'created_at',v_d.created_at,'today',v_d.day = snack._today());
end $$;

revoke all on function snack.gacha_open(text) from public, anon, authenticated;
grant execute on function snack.gacha_open(text) to anon, authenticated;

create function public.snack_open(p_pin text)
returns json language sql stable security invoker set search_path = ''
as $$ select snack.gacha_open(p_pin) $$;

revoke all on function public.snack_open(text) from public;
grant execute on function public.snack_open(text) to anon, authenticated;

notify pgrst, 'reload schema';
