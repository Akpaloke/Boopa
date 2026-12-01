-- Repair Boopa social tables and the push-subscription user_agent column.
-- Safe to rerun. Does not insert content or delete existing data.
-- Run the read-only schema preflight in SUPABASE-SETUP.md before applying.

begin;

do $$
declare
  candidate_tables text;
begin
  select string_agg(format('%I.%I', table_schema, table_name), ', ' order by table_schema, table_name)
    into candidate_tables
  from information_schema.tables
  where table_type = 'BASE TABLE'
    and table_schema not in (
      'pg_catalog', 'information_schema', 'auth', 'storage',
      'extensions', 'realtime', 'vault', 'graphql', 'graphql_public'
    )
    and (
      (
        table_name ~* '(campus|trending)'
        and not (
          table_schema = 'public'
          and table_name in (
            'campus_trending_posts',
            'campus_trending_reactions',
            'campus_trending_reports'
          )
        )
      )
      or (
        table_name ~* '(status|stor(y|ies))'
        and not (table_schema = 'public' and table_name = 'student_statuses')
      )
    );

  if candidate_tables is not null then
    raise exception
      'Potential equivalent campus/status tables already exist: %. Inspect and reconcile them before applying this migration.',
      candidate_tables;
  end if;

  if to_regclass('public.profiles') is null
     or not exists (
       select 1 from information_schema.columns
       where table_schema = 'public'
         and table_name = 'profiles'
         and column_name in ('id', 'university')
       group by table_schema, table_name
       having count(distinct column_name) = 2
     ) then
    raise exception 'Expected public.profiles(id, university) was not found; review the Boopa profile schema first.';
  end if;
end;
$$;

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

alter table public.student_statuses
  add column if not exists body text,
  add column if not exists media_path text,
  add column if not exists media_type text,
  add column if not exists media_mime_type text,
  add column if not exists media_duration_seconds integer,
  add column if not exists hashtags text[] not null default '{}';

do $$
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'student_statuses'
      and column_name = 'content'
  ) then
    execute 'update public.student_statuses set body = coalesce(body, content::text, '''') where body is null';
  else
    update public.student_statuses set body = '' where body is null;
  end if;
  alter table public.student_statuses alter column body set default '';
  alter table public.student_statuses alter column body set not null;
end;
$$;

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

alter table public.campus_trending_posts
  add column if not exists body text,
  add column if not exists media_path text,
  add column if not exists media_type text,
  add column if not exists media_mime_type text,
  add column if not exists media_duration_seconds integer,
  add column if not exists hashtags text[] not null default '{}';

do $$
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'campus_trending_posts'
      and column_name = 'content'
  ) then
    execute 'update public.campus_trending_posts set body = coalesce(body, content::text, '''') where body is null';
  else
    update public.campus_trending_posts set body = '' where body is null;
  end if;
  alter table public.campus_trending_posts alter column body set default '';
  alter table public.campus_trending_posts alter column body set not null;
end;
$$;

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
  reason text not null check (reason in ('inappropriate', 'misleading', 'harassment', 'unsafe', 'other')),
  details text not null default '' check (char_length(details) <= 1000),
  created_at timestamptz not null default now(),
  constraint campus_report_once_per_user unique (post_id, reporter_id)
);

create table if not exists public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  endpoint text not null,
  p256dh text not null,
  auth text not null,
  user_agent text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, endpoint)
);

-- Nullable and no default: existing subscription rows are preserved unchanged.
alter table public.push_subscriptions
  add column if not exists user_agent text;

-- Complete missing keys/relationships on a pre-existing compatible table.
-- An incompatible key or orphaned row raises an error and rolls back safely.
do $$
declare
  target_table regclass;
  id_column smallint;
  first_column smallint;
  second_column smallint;
  profile_id_column smallint;
  pk_exists boolean;
  legacy_owner_column text;
  column_type text;
  column_names text;
  has_rows boolean;
begin
  select attnum into profile_id_column
  from pg_attribute
  where attrelid = 'public.profiles'::regclass and attname = 'id' and not attisdropped;

  target_table := 'public.student_statuses'::regclass;
  select attnum into id_column from pg_attribute where attrelid = target_table and attname = 'id' and not attisdropped;
  select attnum into first_column from pg_attribute where attrelid = target_table and attname = 'author_id' and not attisdropped;
  if id_column is null or first_column is null then
    raise exception 'public.student_statuses exists but is missing id or author_id; inspect and migrate it manually.';
  end if;
  select exists (
    select 1 from pg_constraint
    where conrelid = target_table and contype = 'p' and conkey = array[id_column]
  ) into pk_exists;
  if exists (select 1 from pg_constraint where conrelid = target_table and contype = 'p') and not pk_exists then
    raise exception 'public.student_statuses has a different primary key; inspect it before repair.';
  elsif not pk_exists then
    alter table public.student_statuses add constraint student_statuses_pkey primary key (id);
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid = target_table and confrelid = 'public.profiles'::regclass
      and contype = 'f' and conkey = array[first_column] and confkey = array[profile_id_column]
  ) then
    alter table public.student_statuses
      add constraint student_statuses_author_id_fkey
      foreign key (author_id) references public.profiles(id) on delete cascade;
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'student_statuses'
      and column_name = 'expires_at'
  ) then
    alter table public.student_statuses add column expires_at timestamptz;
  elsif exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'student_statuses'
      and column_name = 'expires_at' and is_generated = 'ALWAYS'
  ) then
    alter table public.student_statuses alter column expires_at drop expression;
  end if;
  update public.student_statuses
    set expires_at = created_at + interval '24 hours'
    where expires_at is null;
  alter table public.student_statuses alter column expires_at set not null;

  target_table := 'public.campus_trending_posts'::regclass;
  select attnum into id_column from pg_attribute where attrelid = target_table and attname = 'id' and not attisdropped;
  select attnum into first_column from pg_attribute where attrelid = target_table and attname = 'author_id' and not attisdropped;
  if id_column is null then
    raise exception 'public.campus_trending_posts is missing id; inspect and migrate it manually.';
  end if;
  if first_column is null then
    select column_name into legacy_owner_column
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'campus_trending_posts'
      and column_name in ('user_id', 'student_id', 'profile_id', 'owner_id')
      and data_type = 'uuid'
    order by case column_name
      when 'user_id' then 1
      when 'student_id' then 2
      when 'profile_id' then 3
      else 4
    end
    limit 1;
    alter table public.campus_trending_posts add column author_id uuid;
    if legacy_owner_column is not null then
      execute format(
        'update public.campus_trending_posts set author_id = %I where author_id is null',
        legacy_owner_column
      );
    else
      select exists (select 1 from public.campus_trending_posts) into has_rows;
      if has_rows then
        select string_agg(format('%I (%s)', column_name, data_type), ', ' order by ordinal_position)
          into column_names
        from information_schema.columns
        where table_schema = 'public' and table_name = 'campus_trending_posts';
        raise exception
          'public.campus_trending_posts has rows but no UUID owner column to map to author_id. Existing columns: %',
          column_names;
      end if;
    end if;
    select attnum into first_column
    from pg_attribute where attrelid = target_table and attname = 'author_id' and not attisdropped;
  else
    select data_type into column_type
    from information_schema.columns
    where table_schema = 'public' and table_name = 'campus_trending_posts' and column_name = 'author_id';
    if column_type <> 'uuid' then
      raise exception 'public.campus_trending_posts.author_id exists but is not uuid; inspect before converting it.';
    end if;
  end if;
  select exists (select 1 from public.campus_trending_posts where author_id is null) into has_rows;
  if has_rows then
    raise exception 'public.campus_trending_posts has rows without an identifiable author; assign authors before continuing.';
  end if;
  alter table public.campus_trending_posts alter column author_id set not null;
  select exists (
    select 1 from pg_constraint
    where conrelid = target_table and contype = 'p' and conkey = array[id_column]
  ) into pk_exists;
  if exists (select 1 from pg_constraint where conrelid = target_table and contype = 'p') and not pk_exists then
    raise exception 'public.campus_trending_posts has a different primary key; inspect it before repair.';
  elsif not pk_exists then
    alter table public.campus_trending_posts add constraint campus_trending_posts_pkey primary key (id);
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid = target_table and confrelid = 'public.profiles'::regclass
      and contype = 'f' and conkey = array[first_column] and confkey = array[profile_id_column]
  ) then
    alter table public.campus_trending_posts
      add constraint campus_trending_posts_author_id_fkey
      foreign key (author_id) references public.profiles(id) on delete cascade;
  end if;

  target_table := 'public.push_subscriptions'::regclass;
  select attnum into id_column from pg_attribute where attrelid = target_table and attname = 'id' and not attisdropped;
  select attnum into first_column from pg_attribute where attrelid = target_table and attname = 'user_id' and not attisdropped;
  if id_column is null or first_column is null then
    raise exception 'public.push_subscriptions exists but is missing id or user_id; inspect it before repair.';
  end if;
  select exists (
    select 1 from pg_constraint
    where conrelid = target_table and contype = 'p' and conkey = array[id_column]
  ) into pk_exists;
  if exists (select 1 from pg_constraint where conrelid = target_table and contype = 'p') and not pk_exists then
    raise exception 'public.push_subscriptions has a different primary key; inspect it before repair.';
  elsif not pk_exists then
    alter table public.push_subscriptions add constraint push_subscriptions_pkey primary key (id);
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid = target_table and confrelid = 'public.profiles'::regclass
      and contype = 'f' and conkey = array[first_column] and confkey = array[profile_id_column]
  ) then
    alter table public.push_subscriptions
      add constraint push_subscriptions_user_id_fkey
      foreign key (user_id) references public.profiles(id) on delete cascade;
  end if;
end;
$$;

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
create index if not exists push_subscriptions_user_idx
  on public.push_subscriptions (user_id);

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
alter table public.push_subscriptions enable row level security;

-- These named permissive policies are recreated to the intended owner/campus rules.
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
  using (exists (select 1 from public.campus_trending_posts post where post.id = post_id));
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

drop policy if exists "Users manage their push subscriptions" on public.push_subscriptions;
create policy "Users manage their push subscriptions"
  on public.push_subscriptions for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- Restrictive guards ensure a different permissive policy cannot widen these boundaries.
drop policy if exists "Boopa guard active status reads" on public.student_statuses;
create policy "Boopa guard active status reads"
  on public.student_statuses as restrictive for select to authenticated
  using (expires_at > now());
drop policy if exists "Boopa guard status inserts" on public.student_statuses;
create policy "Boopa guard status inserts"
  on public.student_statuses as restrictive for insert to authenticated
  with check (
    author_id = auth.uid()
    and (media_path is null or (storage.foldername(media_path))[1] = auth.uid()::text)
  );
drop policy if exists "Boopa guard status deletes" on public.student_statuses;
create policy "Boopa guard status deletes"
  on public.student_statuses as restrictive for delete to authenticated
  using (author_id = auth.uid());

drop policy if exists "Boopa guard campus post reads" on public.campus_trending_posts;
create policy "Boopa guard campus post reads"
  on public.campus_trending_posts as restrictive for select to authenticated
  using (
    author_id = auth.uid()
    or lower(btrim(university)) = lower(btrim(coalesce(
      (select p.university from public.profiles p where p.id = auth.uid()),
      ''
    )))
  );
drop policy if exists "Boopa guard campus post inserts" on public.campus_trending_posts;
create policy "Boopa guard campus post inserts"
  on public.campus_trending_posts as restrictive for insert to authenticated
  with check (
    author_id = auth.uid()
    and lower(btrim(university)) = lower(btrim(coalesce(
      (select p.university from public.profiles p where p.id = auth.uid()),
      ''
    )))
    and (media_path is null or (storage.foldername(media_path))[1] = auth.uid()::text)
  );
drop policy if exists "Boopa guard campus post updates" on public.campus_trending_posts;
create policy "Boopa guard campus post updates"
  on public.campus_trending_posts as restrictive for update to authenticated
  using (author_id = auth.uid())
  with check (
    author_id = auth.uid()
    and lower(btrim(university)) = lower(btrim(coalesce(
      (select p.university from public.profiles p where p.id = auth.uid()),
      ''
    )))
    and (media_path is null or (storage.foldername(media_path))[1] = auth.uid()::text)
  );
drop policy if exists "Boopa guard campus post deletes" on public.campus_trending_posts;
create policy "Boopa guard campus post deletes"
  on public.campus_trending_posts as restrictive for delete to authenticated
  using (author_id = auth.uid());

drop policy if exists "Boopa guard campus reaction reads" on public.campus_trending_reactions;
create policy "Boopa guard campus reaction reads"
  on public.campus_trending_reactions as restrictive for select to authenticated
  using (exists (
    select 1 from public.campus_trending_posts post where post.id = post_id
  ));
drop policy if exists "Boopa guard campus reaction inserts" on public.campus_trending_reactions;
create policy "Boopa guard campus reaction inserts"
  on public.campus_trending_reactions as restrictive for insert to authenticated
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
drop policy if exists "Boopa guard campus reaction deletes" on public.campus_trending_reactions;
create policy "Boopa guard campus reaction deletes"
  on public.campus_trending_reactions as restrictive for delete to authenticated
  using (user_id = auth.uid());

drop policy if exists "Boopa guard campus report reads" on public.campus_trending_reports;
create policy "Boopa guard campus report reads"
  on public.campus_trending_reports as restrictive for select to authenticated
  using (reporter_id = auth.uid());
drop policy if exists "Boopa guard campus report inserts" on public.campus_trending_reports;
create policy "Boopa guard campus report inserts"
  on public.campus_trending_reports as restrictive for insert to authenticated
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

drop policy if exists "Boopa guard push subscription ownership" on public.push_subscriptions;
create policy "Boopa guard push subscription ownership"
  on public.push_subscriptions as restrictive for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'boopa-social-media',
  'boopa-social-media',
  false,
  26214400,
  array['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/webm']
)
on conflict (id) do nothing;

do $$
declare
  bucket_public boolean;
  bucket_size bigint;
  bucket_mime_types text[];
  expected_mime_types text[] := array[
    'image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/webm'
  ];
begin
  select public, file_size_limit, allowed_mime_types
    into bucket_public, bucket_size, bucket_mime_types
  from storage.buckets
  where id = 'boopa-social-media';

  if bucket_public
     or bucket_size is null
     or bucket_size > 26214400
     or bucket_mime_types is null
     or not (bucket_mime_types @> expected_mime_types)
     or not (expected_mime_types @> bucket_mime_types) then
    raise exception
      'Existing boopa-social-media bucket configuration is incompatible; review it manually before applying this migration.';
  end if;
end;
$$;

alter table storage.objects enable row level security;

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

-- Restrict this private bucket even if another permissive storage policy exists.
drop policy if exists "Boopa guard social media reads" on storage.objects;
create policy "Boopa guard social media reads"
  on storage.objects as restrictive for select to public
  using (
    bucket_id <> 'boopa-social-media'
    or (
      auth.role() = 'authenticated'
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
    )
  );
drop policy if exists "Boopa guard social media inserts" on storage.objects;
create policy "Boopa guard social media inserts"
  on storage.objects as restrictive for insert to public
  with check (
    bucket_id <> 'boopa-social-media'
    or (
      auth.role() = 'authenticated'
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
    )
  );
drop policy if exists "Boopa guard social media updates" on storage.objects;
create policy "Boopa guard social media updates"
  on storage.objects as restrictive for update to public
  using (bucket_id <> 'boopa-social-media')
  with check (bucket_id <> 'boopa-social-media');
drop policy if exists "Boopa guard social media deletes" on storage.objects;
create policy "Boopa guard social media deletes"
  on storage.objects as restrictive for delete to public
  using (
    bucket_id <> 'boopa-social-media'
    or (
      auth.role() = 'authenticated'
      and (storage.foldername(name))[1] = auth.uid()::text
      and not exists (
        select 1 from public.student_statuses status
        where status.media_path = name and status.expires_at > now()
      )
      and not exists (
        select 1 from public.campus_trending_posts post
        where post.media_path = name
      )
    )
  );

revoke all on public.student_statuses, public.campus_trending_posts,
  public.campus_trending_reactions, public.campus_trending_reports,
  public.push_subscriptions
  from public, anon, authenticated;
grant usage on schema public to authenticated;
grant select, insert, delete on public.student_statuses to authenticated;
grant select, insert, update, delete on public.campus_trending_posts to authenticated;
grant select, insert, delete on public.campus_trending_reactions to authenticated;
grant select, insert on public.campus_trending_reports to authenticated;
grant select, insert, update, delete on public.push_subscriptions to authenticated;

notify pgrst, 'reload schema';
commit;
