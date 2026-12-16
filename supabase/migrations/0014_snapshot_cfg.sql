-- 0014 · اللقطة الكاملة للمستخدم (بعد المراحل 3–8) — يمكن تشغيله أكثر من مرة
create or replace function kk_snapshot() returns jsonb language plpgsql security definer set search_path = public as $$
declare s jsonb;
begin
  s := kk_snapshot_base();
  if s is null then return null; end if;
  return s || kk_snapshot_extra() || kk_snapshot_extra2() || jsonb_build_object('cfg', kk_cfg());
end $$;
grant execute on function kk_snapshot() to authenticated;
