-- كتاب لكتاب · المرحلة 5: الترتيب بالنقاط والكتب الأكثر طلباً (يمكن تشغيله أكثر من مرة)
create or replace function kk_snapshot_extra2() returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    -- لكل قارئ: تبادلات مكتملة، هدايا أعطاها، إعارات أعطاها، إعارات أخذها، آراء كتبها
    'board', (select coalesce(jsonb_agg(jsonb_build_object('user', p.id, 'sw', coalesce(s.sw, 0), 'gf', coalesce(s.gf, 0),
        'ln', coalesce(s.ln, 0), 'lb', coalesce(s.lb, 0), 'rv', coalesce(v.rv, 0))), '[]')
      from profiles p
      left join (
        select u, count(*) filter (where k = 'sw') sw, count(*) filter (where k = 'gf') gf,
               count(*) filter (where k = 'ln') ln, count(*) filter (where k = 'lb') lb
        from (
          select r.requester_id u, case when r.due_at is not null then 'lb' else 'sw' end k from exchange_requests r where r.status = 'completed'
          union all
          select r.owner_id, case when r.due_at is not null then 'ln' else 'sw' end from exchange_requests r where r.status = 'completed'
          union all
          select r.owner_id, 'gf' from exchange_requests r where r.status = 'completed' and r.due_at is null and r.offered_book is null
        ) x group by u) s on s.u = p.id
      left join (select user_id, count(*) rv from reviews group by user_id) v on v.user_id = p.id
      where p.deleted_at is null and not p.banned and (coalesce(s.sw, 0) + coalesce(s.ln, 0) + coalesce(s.lb, 0) + coalesce(v.rv, 0)) > 0),
    -- الكتب الأكثر طلباً وتبادلاً (حسب العنوان)
    'pop', (select coalesce(jsonb_agg(jsonb_build_object('t', t, 'a', a, 'req', req, 'done', done) order by req desc, done desc), '[]') from (
        select min(b.title) t, min(b.author) a, count(r.id) req, count(r.id) filter (where r.status = 'completed') done
          from exchange_requests r join books b on b.id = r.wanted_book
         where b.kind = 'read'
         group by lower(regexp_replace(b.title, '\s+', ' ', 'g'))
         order by 3 desc, 4 desc limit 40) q));
$$;

create or replace function kk_snapshot() returns jsonb language plpgsql security definer set search_path = public as $$
declare s jsonb;
begin
  s := kk_snapshot_base();
  if s is null then return null; end if;
  return s || kk_snapshot_extra() || kk_snapshot_extra2();
end $$;

grant execute on function kk_snapshot_extra2(), kk_snapshot() to authenticated;
