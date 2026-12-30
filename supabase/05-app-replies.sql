-- Ascent feedback pilot: step 5, answers to notes about the app
-- Tied to the note, so an answer can only ever reach the person who wrote that note.
create table public.app_replies (
  id bigint generated always as identity primary key,
  feedback_id bigint not null references public.app_feedback on delete cascade,
  from_name text not null check (char_length(from_name) between 1 and 60),
  body text not null check (char_length(body) between 1 and 2000),
  created_at timestamptz not null default now(),
  seen_at timestamptz
);
create index app_replies_feedback on public.app_replies (feedback_id);

-- Locked by default: only admins write; people read answers to their own notes, and can mark them as seen
alter table public.app_replies enable row level security;
create policy "read answers to own notes or admin" on public.app_replies for select to authenticated
  using (public.is_admin() or exists (select 1 from public.app_feedback f where f.id = feedback_id and f.user_id = auth.uid()));
create policy "admins answer" on public.app_replies for insert to authenticated
  with check (public.is_admin());
create policy "mark own answers seen" on public.app_replies for update to authenticated
  using (exists (select 1 from public.app_feedback f where f.id = feedback_id and f.user_id = auth.uid()))
  with check (exists (select 1 from public.app_feedback f where f.id = feedback_id and f.user_id = auth.uid()));
revoke all on public.app_replies from anon, authenticated;
grant select on public.app_replies to authenticated;
grant insert (feedback_id, from_name, body) on public.app_replies to authenticated;
grant update (seen_at) on public.app_replies to authenticated;
