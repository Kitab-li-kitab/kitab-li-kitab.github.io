-- كتاب لكتاب · المرحلة 7: صفحة الزوار (بلا حساب) — يمكن تشغيله أكثر من مرة
-- الزائر يشوف: الكتب المتوفرة (بلا اسم صاحبها، والولاية برك)، الأرقام العامة، والأكثر طلباً/تبادلاً.
create or replace function kk_public() returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'books', (select coalesce(jsonb_agg(x order by (x->>'created')::bigint desc), '[]') from (
        select jsonb_build_object('id', b.id, 'kind', b.kind, 'title', b.title, 'author', b.author, 'cat', coalesce(b.category, ''),
          'lang', coalesce(b.language, ''), 'cond', b.condition, 'level', coalesce(b.level, ''), 'subj', coalesce(b.subject, ''),
          'branch', coalesce(b.branch, ''), 'deal', b.deal, 'ed', coalesce(b.edition_year::text, ''), 'loan', b.loan_days,
          'area', kk_wilaya(b.area), 'desc', left(coalesce(b.description, ''), 300), 'img', '', 'hasImg', b.cover is not null,
          'status', 'available', 'created', (extract(epoch from b.created_at) * 1000)::bigint) x
        from books b join profiles p on p.id = b.owner_id
        where b.status = 'available' and p.deleted_at is null and not p.banned
        order by b.created_at desc limit 300) q),
    'stats', jsonb_build_object(
      'avail', (select count(*) from books b join profiles p on p.id = b.owner_id where b.status = 'available' and p.deleted_at is null and not p.banned),
      'readers', (select count(*) from profiles where deleted_at is null and not banned),
      'moved', (select coalesce(sum(case when offered_book is null then 1 else 2 end), 0) from exchange_requests where status = 'completed')),
    'pop', (select coalesce(jsonb_agg(jsonb_build_object('t', t, 'a', a, 'req', req, 'done', done)), '[]') from (
        select min(b.title) t, min(b.author) a, count(r.id) req, count(r.id) filter (where r.status = 'completed') done
          from exchange_requests r join books b on b.id = r.wanted_book
         where b.kind = 'read'
         group by lower(regexp_replace(b.title, '\s+', ' ', 'g'))
         order by 3 desc, 4 desc limit 20) q));
$$;

create or replace function kk_public_covers(p_ids jsonb) returns table (id uuid, cover text)
language sql stable security definer set search_path = public as $$
  select b.id, b.cover from books b
   where b.id::text in (select jsonb_array_elements_text(p_ids)) and b.cover is not null and b.status = 'available' limit 60
$$;

grant execute on function kk_public(), kk_public_covers(jsonb) to anon, authenticated;
