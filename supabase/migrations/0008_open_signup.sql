-- 0008 · التسجيل المفتوح (زرّ في لوحة الإدارة) — يمكن تشغيله أكثر من مرة
alter table app_config add column if not exists open_signup boolean not null default false;

-- رمز الدعوة يلزم غير إذا التسجيل مسكّر
create or replace function check_invite(p_code text) returns boolean
language sql stable security definer set search_path = public as
$$ select exists (select 1 from app_config where open_signup or invite_code = trim(coalesce(p_code, ''))) $$;
grant execute on function check_invite(text) to anon, authenticated;

create or replace function handle_new_user() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from app_config where open_signup or invite_code = trim(coalesce(new.raw_user_meta_data->>'invite',''))) then
    raise exception 'invalid_invite'; end if;
  if coalesce((new.raw_user_meta_data->>'consent')::boolean, false) is not true then raise exception 'consent_required'; end if;
  if coalesce((new.raw_user_meta_data->>'adult')::boolean, false) is not true then raise exception 'adult_required'; end if;
  insert into profiles (id, name, area, consent_at, policy_version, adult_confirmed)
  values (new.id, left(coalesce(nullif(trim(new.raw_user_meta_data->>'name'),''),'?'), 40), coalesce(new.raw_user_meta_data->>'area','cst'),
          now(), coalesce(new.raw_user_meta_data->>'policy_version','1.0'), true);
  return new;
end $$;

-- زرّ المشرف
create or replace function set_open_signup(p_open boolean) returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'not_allowed'; end if;
  update app_config set open_signup = coalesce(p_open, false) where id = 1;
end $$;
grant execute on function set_open_signup(boolean) to authenticated;

-- حالة التسجيل للزوار وللمستخدمين
create or replace function kk_cfg() returns jsonb language sql stable security definer set search_path = public as
$$ select jsonb_build_object('open', coalesce((select open_signup from app_config where id = 1), false)) $$;
grant execute on function kk_cfg() to anon, authenticated;

create or replace function kk_snapshot() returns jsonb language plpgsql security definer set search_path = public as $$
declare s jsonb;
begin
  s := kk_snapshot_base();
  if s is null then return null; end if;
  return s || kk_snapshot_extra() || kk_snapshot_extra2() || jsonb_build_object('cfg', kk_cfg());
end $$;
grant execute on function kk_snapshot() to authenticated;
