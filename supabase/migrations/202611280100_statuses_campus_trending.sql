-- Boopa student statuses and university-scoped campus posts.
-- Safe to apply more than once; no existing data is removed.

create table if not exists public.student_statuses (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references public.profiles(id) on delete cascade,
  body text not null default '' check (char_length(body) <= 1000),
  media_path text,
  media_type text check (media_type in ('image', 'video')),
  media_mime_type text check (
    media_mime_type in ('image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/webm')
  ),
  media_duration_seconds integer,
  hashtags text[] not null default '{}',
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  constraint student_status_has_content check (char_length(btrim(body)) > 0 or media_path is not null),
  constraint student_status_media_metadata check (
    (media_path is null and media_type is null and media_mime_type is null and media_duration_seconds is null)
    or (
      media_path is not null
      and media_type is not null
      and media_mime_type is not null
      and (
        (media_type = 'image' and media_mime_type in ('image/jpeg', 'image/png', 'image/webp') and media_duration_seconds is null)
        or (media_type = 'video' and media_mime_type in ('video/mp4', 'video/webm') and media_duration_seconds between 1 and 60)
      )
    )
  ),
  constraint student_status_media_owner_path check (
    media_path is null or media_path like author_id::text || '/%'
  ),
  constraint student_status_hashtag_limit check (cardinality(hashtags) <= 20)
);

create or replace function public.set_student_status_expiration()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
begin
  new.expires_at := new.created_at + interval '24 hours';
  return new;
end;
$$;
revoke all on function public.set_student_status_expiration() from public, anon, authenticated;

drop trigger if exists student_statuses_set_expiration on public.student_statuses;
create trigger student_statuses_set_expiration
before insert or update on public.student_statuses
for each row execute function public.set_student_status_expiration();

create table if not exists public.campus_trending_posts (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references public.profiles(id) on delete cascade,
  university text not null check (char_length(btrim(university)) between 1 and 200),
  body text not null default '' check (char_length(body) <= 5000),
  media_path text,
  media_type text check (media_type in ('image', 'video')),
  media_mime_type text check (
    media_mime_type in ('image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/webm')
  ),
  media_duration_seconds integer,
  hashtags text[] not null default '{}',
  created_at timestamptz not null default now(),
  constraint campus_post_has_content check (char_length(btrim(body)) > 0 or media_path is not null),
  constraint campus_post_media_metadata check (
    (media_path is null and media_type is null and media_mime_type is null and media_duration_seconds is null)
    or (
      media_path is not null
      and media_type is not null
      and media_mime_type is not null
      and (
        (media_type = 'image' and media_mime_type in ('image/jpeg', 'image/png', 'image/webp') and media_duration_seconds is null)
        or (media_type = 'video' and media_mime_type in ('video/mp4', 'video/webm') and media_duration_seconds between 1 and 60)
      )
    )
  ),
  constraint campus_post_media_owner_path check (
    media_path is null or media_path like author_id::text || '/%'
  ),
  constraint campus_post_hashtag_limit check (cardinality(hashtags) <= 20)
);

create table if not exists public.campus_trending_reactions (
  post_id uuid not null references public.campus_trending_posts(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (post_id, user_id)
);

create table if not exists public.campus_trending_reports (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.campus_trending_posts(id) on delete cascade,
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  reason text not null check (
    reason in ('inappropriate', 'misleading', 'harassment', 'unsafe', 'other')
  ),
  details text not null default '' check (char_length(details) <= 1000),
  created_at timestamptz not null default now(),
  constraint campus_report_once_per_user unique (post_id, reporter_id)
);

create index if not exists student_statuses_active_idx
  on public.student_statuses (expires_at desc, created_at desc);
create index if not exists student_statuses_hashtags_idx
  on public.student_statuses using gin (hashtags);
create unique index if not exists student_statuses_media_path_idx
  on public.student_statuses (media_path) where media_path is not null;
create index if not exists campus_trending_posts_university_created_idx
  on public.campus_trending_posts (lower(btrim(university)), created_at desc);
create index if not exists campus_trending_posts_hashtags_idx
  on public.campus_trending_posts using gin (hashtags);
create unique index if not exists campus_trending_posts_media_path_idx
  on public.campus_trending_posts (media_path) where media_path is not null;
create index if not exists campus_trending_reactions_post_idx
  on public.campus_trending_reactions (post_id);

create or replace function public.set_social_content_created_at()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
begin
  new.created_at := now();
  return new;
end;
$$;
revoke all on function public.set_social_content_created_at() from public, anon, authenticated;

drop trigger if exists student_statuses_set_created_at on public.student_statuses;
create trigger student_statuses_set_created_at
before insert on public.student_statuses
for each row execute function public.set_social_content_created_at();

drop trigger if exists campus_trending_posts_set_created_at on public.campus_trending_posts;
create trigger campus_trending_posts_set_created_at
before insert on public.campus_trending_posts
for each row execute function public.set_social_content_created_at();

alter table public.student_statuses enable row level security;
alter table public.campus_trending_posts enable row level security;
alter table public.campus_trending_reactions enable row level security;
alter table public.campus_trending_reports enable row level security;

drop policy if exists "Students read active statuses" on public.student_statuses;
create policy "Students read active statuses"
  on public.student_statuses for select to authenticated
  using (expires_at > now());
drop policy if exists "Students create their own statuses" on public.student_statuses;
create policy "Students create their own statuses"
  on public.student_statuses for insert to authenticated
  with check (
    author_id = auth.uid()
    and (media_path is null or (storage.foldername(media_path))[1] = auth.uid()::text)
  );
drop policy if exists "Students delete their own statuses" on public.student_statuses;
create policy "Students delete their own statuses"
  on public.student_statuses for delete to authenticated
  using (author_id = auth.uid());

drop policy if exists "Students read their campus posts" on public.campus_trending_posts;
create policy "Students read their campus posts"
  on public.campus_trending_posts for select to authenticated
  using (
    author_id = auth.uid()
    or lower(btrim(university)) = lower(btrim(coalesce(
      (select p.university from public.profiles p where p.id = auth.uid()),
      ''
    )))
  );
drop policy if exists "Students create posts for their campus" on public.campus_trending_posts;
create policy "Students create posts for their campus"
  on public.campus_trending_posts for insert to authenticated
  with check (
    author_id = auth.uid()
    and lower(btrim(university)) = lower(btrim(coalesce(
      (select p.university from public.profiles p where p.id = auth.uid()),
      ''
    )))
    and (media_path is null or (storage.foldername(media_path))[1] = auth.uid()::text)
  );
drop policy if exists "Students update their own campus posts" on public.campus_trending_posts;
create policy "Students update their own campus posts"
  on public.campus_trending_posts for update to authenticated
  using (author_id = auth.uid())
  with check (
    author_id = auth.uid()
    and lower(btrim(university)) = lower(btrim(coalesce(
      (select p.university from public.profiles p where p.id = auth.uid()),
      ''
    )))
    and (media_path is null or (storage.foldername(media_path))[1] = auth.uid()::text)
  );
drop policy if exists "Students delete their own campus posts" on public.campus_trending_posts;
create policy "Students delete their own campus posts"
  on public.campus_trending_posts for delete to authenticated
  using (author_id = auth.uid());

drop policy if exists "Students read campus post reactions" on public.campus_trending_reactions;
create policy "Students read campus post reactions"
  on public.campus_trending_reactions for select to authenticated
  using (exists (
    select 1 from public.campus_trending_posts post
    where post.id = post_id
  ));
drop policy if exists "Students react to campus posts" on public.campus_trending_reactions;
create policy "Students react to campus posts"
  on public.campus_trending_reactions for insert to authenticated
  with check (
    user_id = auth.uid()
    and exists (
      select 1 from public.campus_trending_posts post
      where post.id = post_id
        and lower(btrim(post.university)) = lower(btrim(coalesce(
          (select p.university from public.profiles p where p.id = auth.uid()),
          ''
        )))
    )
  );
drop policy if exists "Students remove their own campus reactions" on public.campus_trending_reactions;
create policy "Students remove their own campus reactions"
  on public.campus_trending_reactions for delete to authenticated
  using (user_id = auth.uid());

drop policy if exists "Students read their own campus reports" on public.campus_trending_reports;
create policy "Students read their own campus reports"
  on public.campus_trending_reports for select to authenticated
  using (reporter_id = auth.uid());
drop policy if exists "Students report visible campus posts" on public.campus_trending_reports;
create policy "Students report visible campus posts"
  on public.campus_trending_reports for insert to authenticated
  with check (
    reporter_id = auth.uid()
    and exists (
      select 1 from public.campus_trending_posts post
      where post.id = post_id
        and post.author_id <> auth.uid()
        and lower(btrim(post.university)) = lower(btrim(coalesce(
          (select p.university from public.profiles p where p.id = auth.uid()),
          ''
        )))
    )
  );

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'boopa-social-media',
  'boopa-social-media',
  false,
  26214400,
  array['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/webm']
)
on conflict (id) do update set
  public = false,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Students read visible social media" on storage.objects;
create policy "Students read visible social media"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'boopa-social-media'
    and (
      exists (
        select 1 from public.student_statuses status
        where status.media_path = name and status.expires_at > now()
      )
      or exists (
        select 1 from public.campus_trending_posts post
        where post.media_path = name
          and (
            post.author_id = auth.uid()
            or lower(btrim(post.university)) = lower(btrim(coalesce(
              (select p.university from public.profiles p where p.id = auth.uid()),
              ''
            )))
          )
      )
    )
  );
drop policy if exists "Students upload their own social media" on storage.objects;
create policy "Students upload their own social media"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'boopa-social-media'
    and (storage.foldername(name))[1] = auth.uid()::text
    and (
      exists (
        select 1 from public.student_statuses status
        where status.media_path = name
          and status.author_id = auth.uid()
          and status.expires_at > now()
      )
      or exists (
        select 1 from public.campus_trending_posts post
        where post.media_path = name and post.author_id = auth.uid()
      )
    )
  );
drop policy if exists "Students delete their own social media" on storage.objects;
create policy "Students delete their own social media"
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'boopa-social-media'
    and (storage.foldername(name))[1] = auth.uid()::text
    and not exists (
      select 1 from public.student_statuses status
      where status.media_path = name and status.expires_at > now()
    )
    and not exists (
      select 1 from public.campus_trending_posts post
      where post.media_path = name
    )
  );

revoke all on public.student_statuses, public.campus_trending_posts,
  public.campus_trending_reactions, public.campus_trending_reports
  from public, anon, authenticated;
grant select, insert, delete on public.student_statuses to authenticated;
grant usage on schema public to authenticated;
grant select, insert, update, delete on public.campus_trending_posts to authenticated;
grant select, insert, delete on public.campus_trending_reactions to authenticated;
grant select, insert on public.campus_trending_reports to authenticated;

notify pgrst, 'reload schema';
