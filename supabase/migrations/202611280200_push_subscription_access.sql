-- Ensure the authenticated client can manage only its own device subscriptions.
alter table public.push_subscriptions enable row level security;

drop policy if exists "Users manage their push subscriptions" on public.push_subscriptions;
create policy "Users manage their push subscriptions"
  on public.push_subscriptions for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

revoke all on public.push_subscriptions from public, anon, authenticated;
grant usage on schema public to authenticated;
grant select, insert, update, delete on public.push_subscriptions to authenticated;

notify pgrst, 'reload schema';
