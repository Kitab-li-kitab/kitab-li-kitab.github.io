-- كتاب لكتاب · المرحلة 3: عدّاد الكتب اللي دارت (يمكن تشغيله أكثر من مرة)
create or replace function kk_snapshot_extra() returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'reviews', (select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'book', v.book_id, 'user', v.user_id, 'stars', v.stars, 'text', v.body,
        'ts', (extract(epoch from v.created_at) * 1000)::bigint) order by v.created_at desc), '[]') from reviews v),
    'featured', (select case when featured_book is null then null else jsonb_build_object('book', featured_book, 'note', coalesce(featured_note,'')) end from app_config where id = 1),
    'pushOn', exists (select 1 from push_subs where user_id = auth.uid()),
    'stats', jsonb_build_object(
      'moved', (select coalesce(sum(case when offered_book is null then 1 else 2 end), 0) from exchange_requests where status = 'completed'),
      'swaps', (select coalesce(jsonb_object_agg(u, n), '{}') from (
          select u, count(*) n from (select requester_id u from exchange_requests where status = 'completed'
                                     union all select owner_id from exchange_requests where status = 'completed') x group by u) y)));
$$;
grant execute on function kk_snapshot_extra() to authenticated;
