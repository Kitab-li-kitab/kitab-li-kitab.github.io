-- 0015 · غلاف الكتاب من رابط (Google Books / Open Library) — يمكن تشغيله أكثر من مرة
alter table books add column if not exists cover_url text;
alter table books drop constraint if exists books_cover_url_check;
alter table books add constraint books_cover_url_check check (cover_url is null or (char_length(cover_url) <= 500
  and cover_url ~ '^https://(books\.google\.com|books\.googleusercontent\.com|covers\.openlibrary\.org)/'));

create or replace function kk_public() returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'books', (select coalesce(jsonb_agg(x order by (x->>'created')::bigint desc), '[]') from (
        select jsonb_build_object('id', b.id, 'kind', b.kind, 'title', b.title, 'author', b.author, 'cat', coalesce(b.category, ''),
          'lang', coalesce(b.language, ''), 'cond', b.condition, 'level', coalesce(b.level, ''), 'subj', coalesce(b.subject, ''),
          'branch', coalesce(b.branch, ''), 'deal', b.deal, 'ed', coalesce(b.edition_year::text, ''), 'loan', b.loan_days,
          'area', kk_wilaya(b.area), 'desc', left(coalesce(b.description, ''), 300), 'img', coalesce(b.cover_url, ''), 'hasImg', b.cover is not null,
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

grant execute on function kk_public() to anon, authenticated;

create or replace function kk_snapshot() returns jsonb language plpgsql security definer set search_path = public as $$
declare s jsonb;
begin
  s := kk_snapshot_base();
  if s is null then return null; end if;
  return s || kk_snapshot_extra() || kk_snapshot_extra2() || jsonb_build_object('cfg', kk_cfg(),
    'curls', (select coalesce(jsonb_object_agg(id, cover_url), '{}') from books where cover_url is not null and status <> 'removed'));
end $$;
grant execute on function kk_snapshot() to authenticated;
