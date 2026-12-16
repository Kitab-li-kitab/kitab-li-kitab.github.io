-- 0016 · نقبلو أغلفة من Wikipedia ثاني — يمكن تشغيله أكثر من مرة
alter table books drop constraint if exists books_cover_url_check;
alter table books add constraint books_cover_url_check check (cover_url is null or (char_length(cover_url) <= 500
  and cover_url ~ '^https://(books\.google\.com|books\.googleusercontent\.com|covers\.openlibrary\.org|upload\.wikimedia\.org)/'));
