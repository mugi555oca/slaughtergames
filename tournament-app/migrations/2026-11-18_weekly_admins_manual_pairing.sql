-- Weekly-Admins: duerfen im Weekly alles, was der App-Admin darf (auch
-- abgeschlossene Turniere aendern, Runden zuruecksetzen, Paarungen setzen,
-- Turniere loeschen) - aber nur dort, nirgends sonst in der App.
create table if not exists public.weekly_admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);
alter table public.weekly_admins enable row level security;
drop policy if exists weekly_admins_read on public.weekly_admins;
create policy weekly_admins_read on public.weekly_admins for select using (public.is_member());
drop policy if exists weekly_admins_write on public.weekly_admins;
create policy weekly_admins_write on public.weekly_admins for all
  using (public.is_app_admin()) with check (public.is_app_admin());

create or replace function public.is_weekly_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_app_admin() or exists (select 1 from public.weekly_admins where user_id = auth.uid());
$$;
grant execute on function public.is_weekly_admin() to anon, authenticated;

create or replace function public.can_edit_tournament(tid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_weekly_admin() or (
    public.is_member()
    and exists (select 1 from public.tournaments t where t.id = tid and t.status = 'active')
  );
$$;

drop policy if exists tournaments_update_member on public.tournaments;
create policy tournaments_update_member on public.tournaments for update
  using (public.is_weekly_admin() or (public.is_member() and status = 'active'))
  with check (public.is_weekly_admin() or public.is_member());
drop policy if exists tournaments_delete_admin_or_owner_active on public.tournaments;
create policy tournaments_delete_admin_or_owner_active on public.tournaments for delete
  using (public.is_weekly_admin() or (owner_id = auth.uid() and status = 'active'));

insert into public.weekly_admins(user_id)
select id from public.profiles where slug in ('frido', 'raul', 'vinc')
on conflict do nothing;

-- Paarungen einer Runde von Hand setzen. pairs = [{"a": uuid, "b": uuid|null}, ...]
-- in Tischreihenfolge; b = null ist das Bye. Es muessen genau die Spieler der
-- Runde sein. Unveraenderte Tische behalten Ergebnis und schicken keinen Push,
-- geaenderte werden neu angelegt (Push "du gegen X" an die Betroffenen).
create or replace function public.set_round_pairings(tid uuid, rno integer, pairs jsonb)
returns integer language plpgsql security definer set search_path = public as $$
declare
  rd record;
  t record;
  p jsonb;
  i integer := 0;
  pa uuid; pb uuid;
  keep uuid;
  kept uuid[] := '{}';
  want uuid[] := '{}';
  have uuid[];
  changed integer := 0;
begin
  if not public.is_weekly_admin() then raise exception 'Nur Weekly-Admins dürfen Paarungen ändern.'; end if;
  select * into t from public.tournaments where id = tid;
  if t is null then raise exception 'Turnier nicht gefunden.'; end if;
  if rno <> t.current_round then raise exception 'Nur die aktuelle Runde kann geändert werden.'; end if;
  select * into rd from public.rounds where tournament_id = tid and round_no = rno;
  if rd is null then raise exception 'Runde nicht gefunden.'; end if;

  -- gleiche Spieler wie bisher, jeder genau einmal, hoechstens ein Bye
  for p in select * from jsonb_array_elements(pairs) loop
    pa := nullif(p->>'a', '')::uuid; pb := nullif(p->>'b', '')::uuid;
    if pa is null then raise exception 'Tisch ohne Spieler.'; end if;
    want := want || pa; if pb is not null then want := want || pb; end if;
  end loop;
  if (select count(*) from jsonb_array_elements(pairs) e where nullif(e->>'b', '') is null) > 1 then
    raise exception 'Höchstens ein Bye.';
  end if;
  select array_agg(x order by x) into have from (
    select player_a_id x from public.matches where round_id = rd.id
    union all select player_b_id from public.matches where round_id = rd.id and player_b_id is not null) s;
  if (select array_agg(x order by x) from unnest(want) x) is distinct from have then
    raise exception 'Jeder Spieler der Runde muss genau einmal vorkommen.';
  end if;

  -- welche Tische bleiben gleich?
  for p in select * from jsonb_array_elements(pairs) loop
    pa := (p->>'a')::uuid; pb := nullif(p->>'b', '')::uuid;
    select id into keep from public.matches where round_id = rd.id
      and ((player_a_id = pa and player_b_id is not distinct from pb)
        or (pb is not null and player_a_id = pb and player_b_id = pa));
    if keep is not null then kept := kept || keep; end if;
  end loop;

  delete from public.matches where round_id = rd.id and not (id = any(kept));
  get diagnostics changed = row_count;
  update public.matches set table_no = -table_no where id = any(kept);   -- Platz fuer neue Tischnummern

  for p in select * from jsonb_array_elements(pairs) loop
    i := i + 1;
    pa := (p->>'a')::uuid; pb := nullif(p->>'b', '')::uuid;
    keep := null;
    select id into keep from public.matches where id = any(kept)
      and ((player_a_id = pa and player_b_id is not distinct from pb)
        or (pb is not null and player_a_id = pb and player_b_id = pa));
    if keep is not null then
      update public.matches set table_no = i where id = keep;
    else
      insert into public.matches (tournament_id, round_id, round_no, table_no, player_a_id, player_b_id, is_bye, result, submitted_at)
      values (tid, rd.id, rno, i, pa, pb, pb is null, case when pb is null then 'BYE' else 'pending' end,
              case when pb is null then now() end);
    end if;
  end loop;

  -- Gegner-Graph und Bye-Merker dieser Runde neu
  delete from public.player_opponents where tournament_id = tid and round_no = rno;
  insert into public.player_opponents (tournament_id, player_id, opponent_id, round_no)
  select tid, x.a, x.b, rno from public.matches m
  cross join lateral (values (m.player_a_id, m.player_b_id), (m.player_b_id, m.player_a_id)) x(a, b)
  where m.round_id = rd.id and not m.is_bye;
  delete from public.player_round_stats where tournament_id = tid and round_no = rno;
  update public.players pl set had_bye = exists (
    select 1 from public.matches m where m.tournament_id = tid and m.is_bye and m.player_a_id = pl.id)
  where pl.tournament_id = tid;

  return changed;
end;
$$;
grant execute on function public.set_round_pairings(uuid, integer, jsonb) to authenticated;
notify pgrst, 'reload schema';
