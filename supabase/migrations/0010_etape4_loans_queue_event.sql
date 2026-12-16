-- كتاب لكتاب · المرحلة 4: الإعارة، رحلة الكتاب، الصف، يوم التبادل (يمكن تشغيله أكثر من مرة)
-- يحتاج المرحلة 3 قبله.

-- ---------- الأعمدة والجداول الجديدة ----------
alter table books add column if not exists loan_days int not null default 0;
alter table books drop constraint if exists books_loan_days_check;
alter table books add constraint books_loan_days_check check (loan_days in (0, 15, 30) and (loan_days = 0 or kind = 'read'));
alter table exchange_requests add column if not exists due_at timestamptz;
alter table exchange_requests add column if not exists returned_at timestamptz;

create table if not exists book_queue (
  book_id    uuid not null references books on delete cascade,
  user_id    uuid not null references profiles on delete cascade,
  created_at timestamptz not null default now(),
  primary key (book_id, user_id)
);
alter table book_queue enable row level security;
drop policy if exists "queue none" on book_queue;
create policy "queue none" on book_queue for select using (false);   -- القراءة عبر kk_snapshot فقط

alter table app_config add column if not exists event_id uuid;
alter table app_config add column if not exists event_at timestamptz;
alter table app_config add column if not exists event_place text;
alter table app_config add column if not exists event_note text;

create table if not exists event_going (
  user_id    uuid primary key references profiles on delete cascade,
  event_id   uuid not null,
  books      uuid[] not null default '{}',
  created_at timestamptz not null default now()
);
alter table event_going enable row level security;
drop policy if exists "going none" on event_going;
create policy "going none" on event_going for select using (false);

-- ---------- طلب كتاب: الإعارة لا تحتاج كتاباً في المقابل ----------
create or replace function request_exchange(p_wanted uuid, p_offered uuid default null, p_note text default null, p_id uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare w books; o books; rid uuid;
begin
  if not is_active_user() then raise exception 'not_allowed'; end if;
  select * into w from books where id = p_wanted for update;
  if w.id is null then raise exception 'not_found'; end if;
  if w.owner_id = auth.uid() then raise exception 'not_allowed'; end if;
  if w.loan_days > 0 then p_offered := null; end if;
  if p_offered is null then
    if w.deal <> 'gift' and w.loan_days = 0 then raise exception 'offer_required'; end if;
  else
    select * into o from books where id = p_offered for update;
    if o.id is null or o.owner_id <> auth.uid() then raise exception 'not_allowed'; end if;
    if o.status <> 'available' then raise exception 'book_locked'; end if;
    if exists (select 1 from exchange_requests where status in ('pending','accepted') and offered_book = p_offered) then raise exception 'book_locked'; end if;
  end if;
  if w.status <> 'available' then raise exception 'book_locked'; end if;
  if exists (select 1 from exchange_requests where status = 'pending' and requester_id = auth.uid() and wanted_book = p_wanted) then raise exception 'already'; end if;
  insert into exchange_requests (id, requester_id, owner_id, wanted_book, offered_book, note)
  values (coalesce(p_id, gen_random_uuid()), auth.uid(), w.owner_id, p_wanted, p_offered, left(p_note, 300)) returning id into rid;
  perform notify(w.owner_id, case when w.loan_days > 0 then 'loan' when p_offered is null then 'gift' else 'req' end, rid);
  return rid;
end $$;

-- ---------- تأكيد الاستلام: في الإعارة يبقى الكتاب ملك صاحبه حتى يرجع ----------
create or replace function confirm_exchange(p_request uuid) returns boolean language plpgsql security definer set search_path = public as $$
declare r exchange_requests; days int;
begin
  select * into r from exchange_requests where id = p_request for update;
  if r.status <> 'accepted' then raise exception 'not_allowed'; end if;
  if auth.uid() = r.requester_id then update exchange_requests set requester_confirmed_at = now() where id = r.id;
  elsif auth.uid() = r.owner_id then update exchange_requests set owner_confirmed_at = now() where id = r.id;
  else raise exception 'not_allowed'; end if;
  select * into r from exchange_requests where id = p_request;
  if r.requester_confirmed_at is not null and r.owner_confirmed_at is not null then
    select loan_days into days from books where id = r.wanted_book;
    if coalesce(days, 0) > 0 then
      update exchange_requests set status = 'completed', updated_at = now(), due_at = now() + make_interval(days => days) where id = r.id;
      -- الكتاب يبقى «reserved» عند المستعير حتى يؤكّد صاحبه رجوعه
    else
      update exchange_requests set status = 'completed', updated_at = now() where id = r.id;
      update books b set owner_id = r.requester_id, status = 'hidden', area = p.area from profiles p where b.id = r.wanted_book  and p.id = r.requester_id;
      if r.offered_book is not null then
        update books b set owner_id = r.owner_id, status = 'hidden', area = p.area from profiles p where b.id = r.offered_book and p.id = r.owner_id;
      end if;
      delete from book_queue q using exchange_requests x where x.id = r.id and ((q.book_id = x.wanted_book and q.user_id = x.requester_id) or (q.book_id = x.offered_book and q.user_id = x.owner_id));
    end if;
    insert into messages (request_id, sender_id, body) values (r.id, null, 'sysDone');
    perform notify(r.requester_id, 'done', r.id); perform notify(r.owner_id, 'done', r.id);
    return true;
  end if;
  perform notify(case when auth.uid() = r.requester_id then r.owner_id else r.requester_id end, 'conf', r.id);
  return false;
end $$;

-- ---------- رجوع كتاب مُعار (يؤكّده صاحب الكتاب) ----------
create or replace function loan_returned(p_request uuid) returns void language plpgsql security definer set search_path = public as $$
declare r exchange_requests;
begin
  select * into r from exchange_requests where id = p_request for update;
  if r.id is null or r.owner_id <> auth.uid() or r.status <> 'completed' or r.due_at is null or r.returned_at is not null then raise exception 'not_allowed'; end if;
  update exchange_requests set returned_at = now() where id = r.id;
  update books set status = 'available' where id = r.wanted_book and status = 'reserved';
  perform notify(r.requester_id, 'ret', r.id);
end $$;

-- ---------- الصف: كي يولّي الكتاب متوفّر، نبّه الأول في الصف ----------
create or replace function queue_on_available() returns trigger language plpgsql security definer set search_path = public as $$
declare q record;
begin
  if new.status = 'available' and old.status is distinct from 'available' then
    delete from book_queue where book_id = new.id and user_id = new.owner_id;
    select * into q from book_queue where book_id = new.id order by created_at limit 1;
    if q.user_id is not null then
      insert into notifications (user_id, type, ref_id) values (q.user_id, 'queue', new.id)
        on conflict (user_id, type, ref_id) do update set read = false, created_at = now();
      delete from book_queue where book_id = new.id and user_id = q.user_id;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists books_queue_pop on books;
create trigger books_queue_pop after update of status on books for each row execute function queue_on_available();

create or replace function join_queue(p_book uuid, p_on boolean) returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_active_user() then raise exception 'not_allowed'; end if;
  if p_on then
    if exists (select 1 from books where id = p_book and owner_id = auth.uid()) then raise exception 'not_allowed'; end if;
    insert into book_queue (book_id, user_id) values (p_book, auth.uid()) on conflict do nothing;
  else
    delete from book_queue where book_id = p_book and user_id = auth.uid();
  end if;
end $$;

-- ---------- يوم التبادل ----------
create or replace function set_event(p_at timestamptz, p_place text, p_note text) returns void language plpgsql security definer set search_path = public as $$
declare eid uuid := gen_random_uuid();
begin
  if not is_admin() then raise exception 'not_allowed'; end if;
  if p_at is null or coalesce(trim(p_place), '') = '' then raise exception 'not_allowed'; end if;
  update app_config set event_id = eid, event_at = p_at, event_place = left(trim(p_place), 80), event_note = nullif(left(trim(coalesce(p_note,'')), 200), '') where id = 1;
  delete from event_going;
  insert into notifications (user_id, type, ref_id)
  select id, 'event', eid from profiles where deleted_at is null and not banned and id <> auth.uid();
end $$;

create or replace function clear_event() returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'not_allowed'; end if;
  update app_config set event_id = null, event_at = null, event_place = null, event_note = null where id = 1;
  delete from event_going;
end $$;

create or replace function set_going(p_on boolean, p_books uuid[] default '{}') returns void language plpgsql security definer set search_path = public as $$
declare eid uuid;
begin
  if not is_active_user() then raise exception 'not_allowed'; end if;
  select event_id into eid from app_config where id = 1;
  if eid is null then raise exception 'not_allowed'; end if;
  if p_on then
    insert into event_going (user_id, event_id, books)
    values (auth.uid(), eid, coalesce((select array_agg(id) from books where id = any (p_books) and owner_id = auth.uid() and status = 'available'), '{}'))
    on conflict (user_id) do update set event_id = excluded.event_id, books = excluded.books;
  else
    delete from event_going where user_id = auth.uid();
  end if;
end $$;

-- ---------- بيانات إضافية في kk_snapshot ----------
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
                                     union all select owner_id from exchange_requests where status = 'completed') x group by u) y)),
    'loans', (select coalesce(jsonb_object_agg(id, loan_days), '{}') from books where loan_days > 0 and status <> 'removed'),
    'reqx', (select coalesce(jsonb_object_agg(id, jsonb_strip_nulls(jsonb_build_object(
        'due', (extract(epoch from due_at) * 1000)::bigint, 'ret', (extract(epoch from returned_at) * 1000)::bigint))), '{}')
      from exchange_requests where due_at is not null and (auth.uid() in (requester_id, owner_id) or is_admin())),
    'journeys', (select coalesce(jsonb_object_agg(book, areas), '{}') from (
        select book, to_jsonb(array_prepend((array_agg(giver order by ts))[1], array_agg(recv order by ts))) areas from (
          select r.wanted_book book, r.updated_at ts, po.area giver, pr.area recv from exchange_requests r
            join profiles po on po.id = r.owner_id join profiles pr on pr.id = r.requester_id
           where r.status = 'completed' and r.due_at is null
          union all
          select r.offered_book, r.updated_at, pr.area, po.area from exchange_requests r
            join profiles po on po.id = r.owner_id join profiles pr on pr.id = r.requester_id
           where r.status = 'completed' and r.due_at is null and r.offered_book is not null) j
        group by book) z),
    'queue', (select coalesce(jsonb_agg(jsonb_build_object('book', q.book_id, 'n', q.n, 'pos', q.pos)), '[]') from (
        select book_id, count(*) n,
               coalesce(max(case when user_id = auth.uid() then rk end), 0) pos
          from (select book_id, user_id, row_number() over (partition by book_id order by created_at) rk from book_queue) s
         group by book_id) q),
    'pend', (select coalesce(jsonb_object_agg(wanted_book, n), '{}') from (select wanted_book, count(*) n from exchange_requests where status = 'pending' group by wanted_book) p),
    'qbooks', (select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'owner', b.owner_id, 'title', b.title, 'author', b.author, 'cat', b.category,
        'cond', b.condition, 'lang', b.language, 'desc', '', 'img', '', 'status', b.status, 'area', b.area,
        'created', (extract(epoch from b.created_at) * 1000)::bigint)), '[]')
      from books b join book_queue q on q.book_id = b.id and q.user_id = auth.uid() where b.status <> 'removed'),
    'event', (select case when event_id is null then null else jsonb_build_object('id', event_id, 'at', (extract(epoch from event_at) * 1000)::bigint,
        'place', event_place, 'note', coalesce(event_note,'')) end from app_config where id = 1),
    'going', (select coalesce(jsonb_agg(jsonb_build_object('user', g.user_id, 'books', to_jsonb(g.books))), '[]') from event_going g
        join app_config c on c.id = 1 and c.event_id = g.event_id),
    'evBooks', (select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'title', b.title, 'author', b.author, 'owner', b.owner_id)), '[]')
        from books b where b.id in (select unnest(books) from event_going) and b.status <> 'removed'));
$$;

-- ---------- حذف الحساب: يمسح أيضاً الصف والمشاركة في يوم التبادل ----------
create or replace function delete_my_account() returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not_allowed'; end if;
  if exists (select 1 from exchange_requests where status = 'accepted' and me in (requester_id, owner_id)) then raise exception 'exchange_in_progress'; end if;
  if exists (select 1 from exchange_requests where status = 'completed' and due_at is not null and returned_at is null and me in (requester_id, owner_id)) then raise exception 'exchange_in_progress'; end if;
  update exchange_requests set status = 'cancelled', updated_at = now() where status = 'pending' and me in (requester_id, owner_id);
  update exchange_requests set status = 'void', updated_at = now()
   where status = 'pending' and (wanted_book in (select id from books where owner_id = me) or offered_book in (select id from books where owner_id = me));
  update books set status = 'removed', description = null, cover_path = null where owner_id = me;
  delete from wishes where user_id = me;
  delete from push_subs where user_id = me;
  delete from reviews where user_id = me;
  delete from book_queue where user_id = me;
  delete from event_going where user_id = me;
  delete from children where parent_id = me;
  delete from notifications where user_id = me;
  update profiles set name = '·', area = '', deleted_at = now() where id = me;
  update auth.users set email = 'deleted-' || me || '@invalid', raw_user_meta_data = '{}' where id = me;
end $$;

-- ---------- الصلاحيات ----------
grant execute on function request_exchange(uuid, uuid, text, uuid), confirm_exchange(uuid), loan_returned(uuid), join_queue(uuid, boolean),
  set_event(timestamptz, text, text), clear_event(), set_going(boolean, uuid[]), kk_snapshot_extra(), delete_my_account() to authenticated;
revoke execute on function queue_on_available() from public, anon, authenticated;
