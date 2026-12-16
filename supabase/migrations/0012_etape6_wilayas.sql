-- كتاب لكتاب · المرحلة 6: كل ولايات الجزائر (يمكن تشغيله أكثر من مرة)
-- المنطقة = حيّ من قسنطينة (cst, alm…) أو ولاية كاملة (w01…w69).
create or replace function kk_wilaya(p_area text) returns text language sql immutable as $$
  select case when p_area ~ '^w[0-9]{2}$' then p_area when coalesce(p_area, '') = '' then '' else 'w25' end
$$;

-- تنبيه الرغبات: الكتاب يطابق إذا كان في الحيّ المختار أو في الولاية المختارة كاملة
create or replace function notify_wishes() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status <> 'available' then return new; end if;
  insert into notifications (user_id, type, ref_id)
  select w.user_id, 'wish', new.id from wishes w
   where w.user_id <> new.owner_id
     and (w.areas is null or cardinality(w.areas) = 0 or new.area = any (w.areas) or kk_wilaya(new.area) = any (w.areas))
     and (  w.kind = 'school' and new.kind = 'school' and w.level = new.level
            and (w.subject is null or w.subject = new.subject)
            and (w.branch is null or new.branch is null or w.branch = new.branch)
         or w.kind = 'read' and new.kind = 'read'
            and (new.title || ' ' || new.author) ilike '%' || w.query || '%')
  on conflict do nothing;
  return new;
end $$;
