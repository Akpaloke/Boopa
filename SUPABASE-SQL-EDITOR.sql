-- BOOPA: run this entire script in Supabase SQL Editor.
-- Include the final COMMIT; a partial selection can end inside a policy and fail to parse.
-- It is safe to rerun and does not delete tables or user data.

begin;

-- Base tables. These are created only when they do not already exist.
-- Existing rows and columns are preserved.
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text,
  email text,
  university text,
  department text,
  level text,
  number text,
  avatar_url text,
  bio text,
  is_verified boolean not null default false,
  verification_status text not null default 'inactive',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  actor_id uuid references public.profiles(id) on delete set null,
  type text not null,
  message text not null,
  read_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references public.profiles(id) on delete cascade,
  receiver_id uuid not null references public.profiles(id) on delete cascade,
  content text not null,
  is_read boolean not null default false,
  created_at timestamptz not null default now(),
  constraint messages_not_self check (sender_id <> receiver_id),
  constraint messages_content_not_empty check (length(btrim(content)) > 0)
);
alter table public.messages enable row level security;

create table if not exists public.active_chat_presence (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  chat_user_id uuid not null references public.profiles(id) on delete cascade,
  updated_at timestamptz not null default now(),
  constraint active_chat_presence_not_self check (user_id <> chat_user_id)
);
create index if not exists active_chat_presence_chat_user_idx
  on public.active_chat_presence(chat_user_id);

create table if not exists public.communities (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  name text not null,
  description text not null default '',
  cat text not null default 'General',
  whatsapp_group_link text,
  is_verified boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.community_verification_subscriptions (
  id uuid primary key default gen_random_uuid(),
  community_id uuid not null references public.communities(id) on delete cascade,
  owner_id uuid not null references public.profiles(id) on delete cascade,
  paystack_customer_code text,
  paystack_subscription_code text unique,
  paystack_email_token text,
  plan_code text not null,
  amount integer not null default 100000,
  status text not null
    check (status in ('pending', 'active', 'cancelled', 'failed', 'expired', 'inactive')),
  next_payment_date timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists community_verification_subscriptions_community_idx
  on public.community_verification_subscriptions(community_id);

create table if not exists public.posts (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references public.profiles(id) on delete cascade,
  community_id uuid references public.communities(id) on delete cascade,
  body text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Profile fields used by the existing frontend.
alter table public.profiles add column if not exists full_name text;
alter table public.profiles add column if not exists university text;
alter table public.profiles add column if not exists department text;
alter table public.profiles add column if not exists level text;
alter table public.profiles add column if not exists email text;
alter table public.profiles add column if not exists number text;
alter table public.profiles add column if not exists avatar_url text;
alter table public.profiles add column if not exists bio text;
alter table public.profiles add column if not exists is_verified boolean not null default false;
alter table public.profiles add column if not exists verification_status text not null default 'inactive';

-- Communities/posts fields used by the existing frontend.
alter table public.communities add column if not exists university text not null default '';
alter table public.communities add column if not exists department text;
alter table public.communities add column if not exists whatsapp_link text;

-- Friend requests and notifications.
create table if not exists public.friend_requests (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references public.profiles(id) on delete cascade,
  receiver_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending', 'accepted', 'declined', 'cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint friend_request_not_self check (sender_id <> receiver_id)
);

alter table public.notifications add column if not exists actor_id uuid;
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.notifications'::regclass
      and conname = 'notifications_actor_id_fkey'
  ) then
    alter table public.notifications
      add constraint notifications_actor_id_fkey
      foreign key (actor_id) references public.profiles(id) on delete set null;
  end if;
end $$;

create unique index if not exists friend_request_one_pair
  on public.friend_requests(least(sender_id, receiver_id), greatest(sender_id, receiver_id))
  where status in ('pending', 'accepted');

-- Profile verification subscriptions.
create table if not exists public.verification_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  paystack_reference text,
  paystack_authorization_url text,
  paystack_access_code text,
  paystack_customer_code text,
  paystack_subscription_code text unique,
  paystack_email_token text,
  paystack_plan_code text not null,
  status text not null
    check (status in ('pending', 'active', 'cancelled', 'failed', 'expired', 'inactive')),
  amount integer not null,
  currency text not null default 'NGN',
  started_at timestamptz,
  next_payment_date timestamptz,
  cancelled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.verification_subscriptions
  add column if not exists paystack_reference text;

drop index if exists public.verification_one_current_subscription;

create unique index if not exists verification_paystack_reference_idx
  on public.verification_subscriptions(paystack_reference)
  where paystack_reference is not null;

create unique index if not exists verification_one_active_per_user
  on public.verification_subscriptions(user_id)
  where status = 'active';

-- Preserve subscription history while clearing abandoned checkout attempts.
-- update public.verification_subscriptions
-- set status = 'cancelled', cancelled_at = now()
-- where status = 'pending';

-- Keep RLS enabled.
alter table public.profiles enable row level security;
alter table public.friend_requests enable row level security;
alter table public.notifications enable row level security;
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
alter table public.push_subscriptions
  add column if not exists user_agent text;
alter table public.push_subscriptions enable row level security;
drop policy if exists "Users manage their push subscriptions" on public.push_subscriptions;
create policy "Users manage their push subscriptions" on public.push_subscriptions for all to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists "Boopa guard push subscription ownership" on public.push_subscriptions;
create policy "Boopa guard push subscription ownership"
  on public.push_subscriptions as restrictive for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);
revoke all on public.push_subscriptions from public, anon, authenticated;
grant usage on schema public to authenticated;
grant select, insert, update, delete on public.push_subscriptions to authenticated;
alter table public.active_chat_presence enable row level security;
alter table public.communities enable row level security;
alter table public.posts enable row level security;
alter table public.community_verification_subscriptions enable row level security;
alter table public.verification_subscriptions enable row level security;

revoke all on public.active_chat_presence from public, anon, authenticated;
grant select, insert, update, delete on public.active_chat_presence to authenticated;
revoke all on public.community_verification_subscriptions from public, anon, authenticated;
grant select on public.community_verification_subscriptions to authenticated;
grant select on public.communities, public.posts to anon, authenticated;
grant insert, update on public.communities to authenticated;
grant insert, update, delete on public.posts to authenticated;

-- Profile policies.
drop policy if exists "Profiles are publicly readable" on public.profiles;
create policy "Profiles are publicly readable"
  on public.profiles for select
  using (true);

drop policy if exists "Users can create own profile" on public.profiles;
create policy "Users can create own profile"
  on public.profiles for insert
  with check (auth.uid() = id);

drop policy if exists "Users update their own profile" on public.profiles;
create policy "Users update their own profile"
  on public.profiles for update
  using (auth.uid() = id)
  with check (auth.uid() = id);

drop view if exists public.public_profiles;
create view public.public_profiles as
select id, full_name, university, department, level, avatar_url, bio,
       is_verified, verification_status, created_at, updated_at
from public.profiles;
grant select on public.public_profiles to authenticated;
revoke select (number) on public.profiles from anon, authenticated;

create or replace function public.get_profile_for_view(target_user_id uuid)
returns table (
  id uuid, full_name text, email text, university text, department text,
  level text, avatar_url text, bio text, is_verified boolean,
  verification_status text, number text, created_at timestamptz, updated_at timestamptz
)
language sql security definer set search_path = public
as $$
  select p.id, p.full_name,
    case when p.id = auth.uid() then p.email else null end,
    p.university, p.department, p.level, p.avatar_url, p.bio,
    p.is_verified, p.verification_status,
    case when p.id = auth.uid() or exists (
      select 1 from public.friend_requests fr
      where fr.status = 'accepted'
        and ((fr.sender_id = auth.uid() and fr.receiver_id = p.id)
          or (fr.receiver_id = auth.uid() and fr.sender_id = p.id))
    ) then p.number else null end,
    p.created_at, p.updated_at
  from public.profiles p
  where p.id = target_user_id;
$$;
revoke all on function public.get_profile_for_view(uuid) from public;
grant execute on function public.get_profile_for_view(uuid) to authenticated;

do $$
begin
  alter publication supabase_realtime add table public.notifications;
exception when duplicate_object then null;
end
$$;
alter table public.notifications replica identity full;

-- Prevent browser clients from changing verification fields.
create or replace function public.prevent_client_verification_changes()
returns trigger
language plpgsql
security invoker
as $$
begin
  if auth.role() = 'authenticated'
     and (new.is_verified is distinct from old.is_verified
       or new.verification_status is distinct from old.verification_status) then
    raise exception 'Verification status is managed by the payment backend';
  end if;
  return new;
end;
$$;

drop trigger if exists protect_profile_verification on public.profiles;
create trigger protect_profile_verification
before update on public.profiles
for each row execute function public.prevent_client_verification_changes();

-- Friend-request policies.
drop policy if exists "Users create requests as themselves" on public.friend_requests;
create policy "Users create requests as themselves"
  on public.friend_requests for insert
  with check (auth.uid() = sender_id and sender_id <> receiver_id);

drop policy if exists "Users read their requests" on public.friend_requests;
create policy "Users read their requests"
  on public.friend_requests for select
  using (auth.uid() = sender_id or auth.uid() = receiver_id);

drop policy if exists "Receivers accept or decline requests" on public.friend_requests;
drop policy if exists "Users update their own friend requests" on public.friend_requests;
create policy "Receivers accept or decline requests"
  on public.friend_requests for update
  using (auth.uid() = receiver_id)
  with check (auth.uid() = receiver_id);

-- Community and feed policies.
drop policy if exists "Communities are public" on public.communities;
create policy "Communities are public"
  on public.communities for select to anon, authenticated using (true);
drop policy if exists "Owners create communities" on public.communities;
create policy "Owners create communities"
  on public.communities for insert to authenticated
  with check (auth.uid() = owner_id);
drop policy if exists "Owners update communities" on public.communities;
create policy "Owners update communities"
  on public.communities for update to authenticated
  using (auth.uid() = owner_id)
  with check (auth.uid() = owner_id);
drop policy if exists "Boopa guard community inserts" on public.communities;
create policy "Boopa guard community inserts"
  on public.communities as restrictive for insert to authenticated
  with check (auth.uid() = owner_id);
drop policy if exists "Boopa guard community updates" on public.communities;
create policy "Boopa guard community updates"
  on public.communities as restrictive for update to authenticated
  using (auth.uid() = owner_id)
  with check (auth.uid() = owner_id);

drop policy if exists "Posts are public" on public.posts;
create policy "Posts are public"
  on public.posts for select to anon, authenticated using (true);
drop policy if exists "Users create their own posts" on public.posts;
create policy "Users create their own posts"
  on public.posts for insert to authenticated
  with check (auth.uid() = author_id);
drop policy if exists "Users edit their own posts" on public.posts;
create policy "Users edit their own posts"
  on public.posts for update to authenticated
  using (auth.uid() = author_id)
  with check (auth.uid() = author_id);
drop policy if exists "Users delete their own posts" on public.posts;
create policy "Users delete their own posts"
  on public.posts for delete to authenticated
  using (auth.uid() = author_id);
drop policy if exists "Boopa guard post inserts" on public.posts;
create policy "Boopa guard post inserts"
  on public.posts as restrictive for insert to authenticated
  with check (auth.uid() = author_id);
drop policy if exists "Boopa guard post updates" on public.posts;
create policy "Boopa guard post updates"
  on public.posts as restrictive for update to authenticated
  using (auth.uid() = author_id)
  with check (auth.uid() = author_id);
drop policy if exists "Boopa guard post deletes" on public.posts;
create policy "Boopa guard post deletes"
  on public.posts as restrictive for delete to authenticated
  using (auth.uid() = author_id);

drop policy if exists "Owners read community subscriptions" on public.community_verification_subscriptions;
create policy "Owners read community subscriptions"
  on public.community_verification_subscriptions for select to authenticated
  using (auth.uid() = owner_id);
drop policy if exists "Boopa guard community subscription reads" on public.community_verification_subscriptions;
create policy "Boopa guard community subscription reads"
  on public.community_verification_subscriptions as restrictive for select to authenticated
  using (auth.uid() = owner_id);

drop policy if exists "Users manage their own chat presence" on public.active_chat_presence;
create policy "Users manage their own chat presence"
  on public.active_chat_presence for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);
drop policy if exists "Boopa guard chat presence ownership" on public.active_chat_presence;
create policy "Boopa guard chat presence ownership"
  on public.active_chat_presence as restrictive for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

drop policy if exists "Users read their messages" on public.messages;
create policy "Users read their messages"
  on public.messages for select
  using (auth.uid() = sender_id or auth.uid() = receiver_id);

drop policy if exists "Connected users send messages" on public.messages;
create policy "Connected users send messages"
  on public.messages for insert
  with check (
    auth.uid() = sender_id
    and sender_id <> receiver_id
    and exists (
      select 1 from public.friend_requests fr
      where fr.status = 'accepted'
        and ((fr.sender_id = sender_id and fr.receiver_id = receiver_id)
          or (fr.sender_id = receiver_id and fr.receiver_id = sender_id))
    )
  );

drop policy if exists "Recipients mark messages read" on public.messages;
create policy "Recipients mark messages read"
  on public.messages for update
  using (auth.uid() = receiver_id)
  with check (auth.uid() = receiver_id);

create or replace function public.protect_message_fields()
returns trigger language plpgsql security invoker
as $$
begin
  if new.sender_id is distinct from old.sender_id
     or new.receiver_id is distinct from old.receiver_id
     or new.content is distinct from old.content
     or new.created_at is distinct from old.created_at then
    raise exception 'Message content cannot be changed.';
  end if;
  return new;
end;
$$;
drop trigger if exists protect_message_fields on public.messages;
create trigger protect_message_fields before update on public.messages
for each row execute function public.protect_message_fields();

-- Notification policies.
drop policy if exists "Users read their notifications" on public.notifications;
create policy "Users read their notifications"
  on public.notifications for select
  using (auth.uid() = user_id);

drop policy if exists "Users mark their notifications read" on public.notifications;
create policy "Users mark their notifications read"
  on public.notifications for update
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- Verification status is readable only by the signed-in owner.
drop policy if exists "Users can read their own verification subscription" on public.verification_subscriptions;
create policy "Users can read their own verification subscription"
  on public.verification_subscriptions for select
  using (auth.uid() = user_id);

-- Avatar bucket and owner-only write policies.
insert into storage.buckets (id, name, public)
values ('avatars', 'avatars', true)
on conflict (id) do update set public = true;

drop policy if exists "Avatar images are publicly readable" on storage.objects;
create policy "Avatar images are publicly readable"
  on storage.objects for select
  using (bucket_id = 'avatars');

drop policy if exists "Users upload their own avatar" on storage.objects;
create policy "Users upload their own avatar"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'avatars'
    and auth.uid()::text = (storage.foldername(name))[1]
  );

drop policy if exists "Users update their own avatar" on storage.objects;
create policy "Users update their own avatar"
  on storage.objects for update to authenticated
  using (
    bucket_id = 'avatars'
    and auth.uid()::text = (storage.foldername(name))[1]
  )
  with check (
    bucket_id = 'avatars'
    and auth.uid()::text = (storage.foldername(name))[1]
  );

drop policy if exists "Users delete their own avatar" on storage.objects;
create policy "Users delete their own avatar"
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'avatars'
    and auth.uid()::text = (storage.foldername(name))[1]
  );

-- Existing notification behavior.
create or replace function public.notify_friend_request()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.notifications(user_id, actor_id, type, message)
  values (new.receiver_id, new.sender_id, 'friend_request',
          coalesce((select full_name from public.profiles where id = new.sender_id), 'Someone')
          || ' sent you a friend request.');
  return new;
end;
$$;

drop trigger if exists friend_request_notification on public.friend_requests;
create trigger friend_request_notification
after insert on public.friend_requests
for each row execute function public.notify_friend_request();

create or replace function public.sync_friend_request_status()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.status = 'accepted' and old.status is distinct from new.status then
    insert into public.notifications(user_id, actor_id, type, message)
    values (new.sender_id, new.receiver_id, 'friend_request_accepted',
            coalesce((select full_name from public.profiles where id = new.receiver_id), 'Someone')
            || ' accepted your friend request.');
  end if;
  return new;
end;
$$;

drop trigger if exists friend_request_status_notification on public.friend_requests;
create trigger friend_request_status_notification
after update of status on public.friend_requests
for each row execute function public.sync_friend_request_status();

create or replace function public.notify_new_message()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.notifications(user_id, actor_id, type, message)
  values (
    new.receiver_id,
    new.sender_id,
    'message',
    coalesce((select full_name from public.profiles where id = new.sender_id), 'Someone')
      || ' sent you a new message.'
  );
  return new;
end;
$$;

drop trigger if exists message_notification on public.messages;
create trigger message_notification
after insert on public.messages
for each row execute function public.notify_new_message();

do $$
begin
  alter publication supabase_realtime add table public.messages;
exception when duplicate_object then null;
end
$$;
alter table public.messages replica identity full;

-- Statuses, Campus Trending, and their supporting relations.
-- Stop rather than creating duplicate canonical data alongside likely equivalents.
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
      'Potential equivalent campus/status tables already exist: %. Inspect and reconcile them before continuing.',
      candidate_tables;
  end if;

  if not exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'profiles'
      and column_name in ('id', 'university')
    group by table_schema, table_name
    having count(distinct column_name) = 2
  ) then
    raise exception 'Expected public.profiles(id, university) was not found; inspect the profile schema first.';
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
  expires_at timestamptz generated always as (created_at + interval '24 hours') stored,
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

-- Normalize older status tables without dropping their legacy columns.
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

-- Normalize older campus-post tables without dropping their legacy columns.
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
  reason text not null check (
    reason in ('inappropriate', 'misleading', 'harassment', 'unsafe', 'other')
  ),
  details text not null default '' check (char_length(details) <= 1000),
  created_at timestamptz not null default now(),
  constraint campus_report_once_per_user unique (post_id, reporter_id)
);

-- Existing relations must match the expected owner keys and status expiry semantics.
do $$
declare
  target_table regclass;
  id_column smallint;
  owner_column smallint;
  profile_id_column smallint;
  expiration_expression text;
  expiration_column_exists boolean;
  legacy_owner_column text;
  column_names text;
  column_type text;
  has_rows boolean;
  pk_exists boolean;
begin
  select attnum into profile_id_column
  from pg_attribute
  where attrelid = 'public.profiles'::regclass
    and attname = 'id'
    and not attisdropped;

  target_table := 'public.student_statuses'::regclass;
  select attnum into id_column
  from pg_attribute where attrelid = target_table and attname = 'id' and not attisdropped;
  select attnum into owner_column
  from pg_attribute where attrelid = target_table and attname = 'author_id' and not attisdropped;
  if id_column is null then
    alter table public.student_statuses add column id uuid;
    if exists (
      select 1 from information_schema.columns
      where table_schema = 'public' and table_name = 'student_statuses'
        and column_name = 'status_id' and data_type = 'uuid'
    ) then
      update public.student_statuses set id = status_id where id is null;
    end if;
    update public.student_statuses set id = gen_random_uuid() where id is null;
    alter table public.student_statuses alter column id set default gen_random_uuid();
    alter table public.student_statuses alter column id set not null;
    select attnum into id_column
    from pg_attribute where attrelid = target_table and attname = 'id' and not attisdropped;
  else
    select data_type into column_type
    from information_schema.columns
    where table_schema = 'public' and table_name = 'student_statuses' and column_name = 'id';
    if column_type <> 'uuid' then
      raise exception 'public.student_statuses.id exists but is not uuid; inspect before converting it.';
    end if;
  end if;
  update public.student_statuses set id = gen_random_uuid() where id is null;
  alter table public.student_statuses alter column id set default gen_random_uuid();
  alter table public.student_statuses alter column id set not null;

  if owner_column is null then
    select column_name into legacy_owner_column
    from information_schema.columns
    where table_schema = 'public' and table_name = 'student_statuses'
      and column_name in ('user_id', 'student_id', 'profile_id', 'owner_id')
      and data_type = 'uuid'
    order by case column_name
      when 'user_id' then 1
      when 'student_id' then 2
      when 'profile_id' then 3
      else 4
    end
    limit 1;

    alter table public.student_statuses add column author_id uuid;
    if legacy_owner_column is not null then
      execute format(
        'update public.student_statuses set author_id = %I where author_id is null',
        legacy_owner_column
      );
    else
      select exists (select 1 from public.student_statuses) into has_rows;
      if has_rows then
        select string_agg(format('%I (%s)', column_name, data_type), ', ' order by ordinal_position)
          into column_names
        from information_schema.columns
        where table_schema = 'public' and table_name = 'student_statuses';
        raise exception
          'public.student_statuses has rows but no UUID owner column to map to author_id. Existing columns: %',
          column_names;
      end if;
    end if;
    select attnum into owner_column
    from pg_attribute where attrelid = target_table and attname = 'author_id' and not attisdropped;
  else
    select data_type into column_type
    from information_schema.columns
    where table_schema = 'public' and table_name = 'student_statuses' and column_name = 'author_id';
    if column_type <> 'uuid' then
      raise exception 'public.student_statuses.author_id exists but is not uuid; inspect before converting it.';
    end if;
  end if;

  select exists (
    select 1 from public.student_statuses where author_id is null
  ) into has_rows;
  if has_rows then
    raise exception 'public.student_statuses has rows without an identifiable author; assign authors before continuing.';
  end if;
  alter table public.student_statuses alter column author_id set not null;

  select exists (
    select 1 from pg_constraint
    where conrelid = target_table and contype = 'p' and conkey = array[id_column]
  ) into pk_exists;
  if not pk_exists and not exists (
    select 1 from pg_constraint where conrelid = target_table and contype = 'p'
  ) then
    alter table public.student_statuses add constraint student_statuses_pkey primary key (id);
  elsif not pk_exists then
    create unique index if not exists student_statuses_id_uidx
      on public.student_statuses(id);
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid = target_table and confrelid = 'public.profiles'::regclass
      and contype = 'f' and conkey = array[owner_column] and confkey = array[profile_id_column]
  ) then
    alter table public.student_statuses
      add constraint student_statuses_author_id_fkey
      foreign key (author_id) references public.profiles(id) on delete cascade;
  end if;
  select exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'student_statuses'
      and column_name = 'expires_at'
  ) into expiration_column_exists;
  select generation_expression into expiration_expression
  from information_schema.columns
  where table_schema = 'public'
    and table_name = 'student_statuses'
    and column_name = 'expires_at'
    and is_generated = 'ALWAYS';

  if expiration_expression is null
     or expiration_expression not ilike '%created_at%'
     or not (
       expiration_expression ilike '%24%'
       or expiration_expression ilike '%1 day%'
     ) then
    if expiration_column_exists then
      if exists (
        select 1 from information_schema.columns
        where table_schema = 'public' and table_name = 'student_statuses'
          and column_name = 'expires_at_legacy'
      ) then
        raise exception 'Both incompatible expires_at and expires_at_legacy columns exist; review this table manually.';
      end if;
      alter table public.student_statuses rename column expires_at to expires_at_legacy;
    end if;
    alter table public.student_statuses
      add column expires_at timestamptz
      generated always as (created_at + interval '24 hours') stored;
    select generation_expression into expiration_expression
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'student_statuses'
      and column_name = 'expires_at'
      and is_generated = 'ALWAYS';
  end if;
  if expiration_expression is null
     or expiration_expression not ilike '%created_at%'
     or not (
       expiration_expression ilike '%24%'
       or expiration_expression ilike '%1 day%'
     ) then
    raise exception 'public.student_statuses.expires_at must be generated from created_at plus 24 hours; inspect its current definition.';
  end if;

  target_table := 'public.campus_trending_posts'::regclass;
  select attnum into id_column
  from pg_attribute where attrelid = target_table and attname = 'id' and not attisdropped;
  select attnum into owner_column
  from pg_attribute where attrelid = target_table and attname = 'author_id' and not attisdropped;
  if id_column is null then
    alter table public.campus_trending_posts add column id uuid;
    if exists (
      select 1 from information_schema.columns
      where table_schema = 'public' and table_name = 'campus_trending_posts'
        and column_name = 'post_id' and data_type = 'uuid'
    ) then
      update public.campus_trending_posts set id = post_id where id is null;
    end if;
    update public.campus_trending_posts set id = gen_random_uuid() where id is null;
    alter table public.campus_trending_posts alter column id set default gen_random_uuid();
    alter table public.campus_trending_posts alter column id set not null;
    select attnum into id_column
    from pg_attribute where attrelid = target_table and attname = 'id' and not attisdropped;
  else
    select data_type into column_type
    from information_schema.columns
    where table_schema = 'public' and table_name = 'campus_trending_posts' and column_name = 'id';
    if column_type <> 'uuid' then
      raise exception 'public.campus_trending_posts.id exists but is not uuid; inspect before converting it.';
    end if;
  end if;
  update public.campus_trending_posts set id = gen_random_uuid() where id is null;
  alter table public.campus_trending_posts alter column id set default gen_random_uuid();
  alter table public.campus_trending_posts alter column id set not null;

  if owner_column is null then
    select column_name into legacy_owner_column
    from information_schema.columns
    where table_schema = 'public' and table_name = 'campus_trending_posts'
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
    select attnum into owner_column
    from pg_attribute where attrelid = target_table and attname = 'author_id' and not attisdropped;
  else
    select data_type into column_type
    from information_schema.columns
    where table_schema = 'public' and table_name = 'campus_trending_posts' and column_name = 'author_id';
    if column_type <> 'uuid' then
      raise exception 'public.campus_trending_posts.author_id exists but is not uuid; inspect before converting it.';
    end if;
  end if;

  select exists (
    select 1 from public.campus_trending_posts where author_id is null
  ) into has_rows;
  if has_rows then
    raise exception 'public.campus_trending_posts has rows without an identifiable author; assign authors before continuing.';
  end if;
  alter table public.campus_trending_posts alter column author_id set not null;

  select exists (
    select 1 from pg_constraint
    where conrelid = target_table and contype = 'p' and conkey = array[id_column]
  ) into pk_exists;
  if not pk_exists and not exists (
    select 1 from pg_constraint where conrelid = target_table and contype = 'p'
  ) then
    alter table public.campus_trending_posts add constraint campus_trending_posts_pkey primary key (id);
  elsif not pk_exists then
    create unique index if not exists campus_trending_posts_id_uidx
      on public.campus_trending_posts(id);
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid = target_table and confrelid = 'public.profiles'::regclass
      and contype = 'f' and conkey = array[owner_column] and confkey = array[profile_id_column]
  ) then
    alter table public.campus_trending_posts
      add constraint campus_trending_posts_author_id_fkey
      foreign key (author_id) references public.profiles(id) on delete cascade;
  end if;
end;
$$;

-- Complete keys on any already-present support tables without touching rows.
do $$
declare
  target_table regclass;
  id_column smallint;
  first_column smallint;
  second_column smallint;
  endpoint_column smallint;
  profile_id_column smallint;
  post_id_column smallint;
  pk_exists boolean;
begin
  select attnum into profile_id_column
  from pg_attribute
  where attrelid = 'public.profiles'::regclass
    and attname = 'id'
    and not attisdropped;
  select attnum into post_id_column
  from pg_attribute
  where attrelid = 'public.campus_trending_posts'::regclass
    and attname = 'id'
    and not attisdropped;

  target_table := 'public.campus_trending_reactions'::regclass;
  select attnum into first_column
  from pg_attribute where attrelid = target_table and attname = 'post_id' and not attisdropped;
  select attnum into second_column
  from pg_attribute where attrelid = target_table and attname = 'user_id' and not attisdropped;
  if first_column is null or second_column is null then
    raise exception 'public.campus_trending_reactions is missing post_id or user_id.';
  end if;
  select exists (
    select 1 from pg_constraint
    where conrelid = target_table and contype = 'p'
      and conkey = array[first_column, second_column]
  ) into pk_exists;
  if exists (select 1 from pg_constraint where conrelid = target_table and contype = 'p') and not pk_exists then
    raise exception 'public.campus_trending_reactions has an incompatible primary key.';
  elsif not pk_exists then
    alter table public.campus_trending_reactions
      add constraint campus_trending_reactions_pkey primary key (post_id, user_id);
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid = target_table and confrelid = 'public.campus_trending_posts'::regclass
      and contype = 'f' and conkey = array[first_column] and confkey = array[post_id_column]
  ) then
    alter table public.campus_trending_reactions
      add constraint campus_trending_reactions_post_id_fkey
      foreign key (post_id) references public.campus_trending_posts(id) on delete cascade;
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid = target_table and confrelid = 'public.profiles'::regclass
      and contype = 'f' and conkey = array[second_column] and confkey = array[profile_id_column]
  ) then
    alter table public.campus_trending_reactions
      add constraint campus_trending_reactions_user_id_fkey
      foreign key (user_id) references public.profiles(id) on delete cascade;
  end if;

  target_table := 'public.campus_trending_reports'::regclass;
  select attnum into id_column
  from pg_attribute where attrelid = target_table and attname = 'id' and not attisdropped;
  select attnum into first_column
  from pg_attribute where attrelid = target_table and attname = 'post_id' and not attisdropped;
  select attnum into second_column
  from pg_attribute where attrelid = target_table and attname = 'reporter_id' and not attisdropped;
  if id_column is null or first_column is null or second_column is null then
    raise exception 'public.campus_trending_reports is missing id, post_id, or reporter_id.';
  end if;
  select exists (
    select 1 from pg_constraint
    where conrelid = target_table and contype = 'p' and conkey = array[id_column]
  ) into pk_exists;
  if exists (select 1 from pg_constraint where conrelid = target_table and contype = 'p') and not pk_exists then
    raise exception 'public.campus_trending_reports has an incompatible primary key.';
  elsif not pk_exists then
    alter table public.campus_trending_reports
      add constraint campus_trending_reports_pkey primary key (id);
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid = target_table and confrelid = 'public.campus_trending_posts'::regclass
      and contype = 'f' and conkey = array[first_column] and confkey = array[post_id_column]
  ) then
    alter table public.campus_trending_reports
      add constraint campus_trending_reports_post_id_fkey
      foreign key (post_id) references public.campus_trending_posts(id) on delete cascade;
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid = target_table and confrelid = 'public.profiles'::regclass
      and contype = 'f' and conkey = array[second_column] and confkey = array[profile_id_column]
  ) then
    alter table public.campus_trending_reports
      add constraint campus_trending_reports_reporter_id_fkey
      foreign key (reporter_id) references public.profiles(id) on delete cascade;
  end if;

  target_table := 'public.push_subscriptions'::regclass;
  select attnum into id_column
  from pg_attribute where attrelid = target_table and attname = 'id' and not attisdropped;
  select attnum into first_column
  from pg_attribute where attrelid = target_table and attname = 'user_id' and not attisdropped;
  select attnum into endpoint_column
  from pg_attribute where attrelid = target_table and attname = 'endpoint' and not attisdropped;
  if id_column is null or first_column is null or endpoint_column is null then
    raise exception 'public.push_subscriptions is missing id, user_id, or endpoint.';
  end if;
  select exists (
    select 1 from pg_constraint
    where conrelid = target_table and contype = 'p' and conkey = array[id_column]
  ) into pk_exists;
  if exists (select 1 from pg_constraint where conrelid = target_table and contype = 'p') and not pk_exists then
    raise exception 'public.push_subscriptions has an incompatible primary key.';
  elsif not pk_exists then
    alter table public.push_subscriptions
      add constraint push_subscriptions_pkey primary key (id);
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
  if not exists (
    select 1 from pg_constraint
    where conrelid = target_table and contype = 'u'
      and conkey = array[first_column, endpoint_column]
  ) then
    raise exception 'public.push_subscriptions must have a unique (user_id, endpoint) constraint.';
  end if;
end;
$$;

create index if not exists student_statuses_active_idx
  on public.student_statuses (expires_at desc, created_at desc);
create index if not exists student_statuses_active_24h_idx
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
alter table storage.objects enable row level security;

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

drop policy if exists "Students read campus post reactions" on public.campus_trending_reactions;
create policy "Students read campus post reactions"
  on public.campus_trending_reactions for select to authenticated
  using (exists (
    select 1 from public.campus_trending_posts post where post.id = post_id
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
  select b.public, b.file_size_limit, b.allowed_mime_types
    into bucket_public, bucket_size, bucket_mime_types
  from storage.buckets b
  where b.id = 'boopa-social-media';

  if bucket_public
     or bucket_size is null
     or bucket_size > 26214400
     or bucket_mime_types is null
     or not (bucket_mime_types @> expected_mime_types)
     or not (expected_mime_types @> bucket_mime_types) then
    raise exception
      'Existing boopa-social-media bucket settings are incompatible; review them manually before continuing.';
  end if;
end;
$$;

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
  public.campus_trending_reactions, public.campus_trending_reports
  from public, anon, authenticated;
grant usage on schema public to authenticated;
grant select, insert, delete on public.student_statuses to authenticated;
grant select, insert, update, delete on public.campus_trending_posts to authenticated;
grant select, insert, delete on public.campus_trending_reactions to authenticated;
grant select, insert on public.campus_trending_reports to authenticated;

notify pgrst, 'reload schema';
commit;
