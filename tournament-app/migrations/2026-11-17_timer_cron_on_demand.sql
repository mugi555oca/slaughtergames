-- Der Gratis-Server (430 MB RAM) lagert staendig aus und stockt dann 5-30 s.
-- Der Rundentimer-Job startete jede Minute einen eigenen Prozess - rund um die
-- Uhr. Jetzt laeuft er nur, solange ein Timer tickt: Timer starten plant ihn
-- ein, und ist kein Timer mehr offen, plant er sich selbst wieder aus.

create or replace function public.round_timers_check()
returns void language plpgsql security definer set search_path = public as $$
declare r record; targets uuid[];
begin
  for r in
    select rd.id, rd.round_no, rd.tournament_id, t.name
    from public.rounds rd join public.tournaments t on t.id = rd.tournament_id
    where rd.timer_ends_at <= now() and not rd.timer_notified and t.status = 'active'
      and rd.round_no = t.current_round
  loop
    update public.rounds set timer_notified = true where id = r.id;
    select array_agg(distinct pr.id) into targets
    from public.players p join public.profiles pr on pr.slug = p.slug where p.tournament_id = r.tournament_id;
    perform public.push_only(targets, 'timer', '⏰ Zeit is aus! · ' || r.name,
      public.pick(array['Runde ' || r.round_no || ' is vorbei. Letzte Züge, dann Ergebnis eintragen!',
                        'Runde ' || r.round_no || ': Zeit! Wer jetzt no denkt, verliert 😤',
                        'Runde ' || r.round_no || ': Aus die Maus. Ergebnisse her!']),
      '/tournament-app/round.html?tournament=' || r.tournament_id, 'timer-' || r.id);
  end loop;

  -- nichts mehr offen? Job abmelden
  if not exists (
    select 1 from public.rounds rd join public.tournaments t on t.id = rd.tournament_id
    where rd.timer_ends_at is not null and not rd.timer_notified and t.status = 'active'
      and rd.round_no = t.current_round and rd.timer_ends_at > now() - interval '1 hour'
  ) then
    perform cron.unschedule('sg-round-timers') where exists (select 1 from cron.job where jobname = 'sg-round-timers');
  end if;
end;
$$;

-- Timer gestartet/verlaengert -> Job einplanen (falls noch nicht da)
create or replace function public.rounds_timer_schedule()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.timer_ends_at is not null and not new.timer_notified
     and not exists (select 1 from cron.job where jobname = 'sg-round-timers') then
    perform cron.schedule('sg-round-timers', '* * * * *', 'select public.round_timers_check()');
  end if;
  return new;
end;
$$;
drop trigger if exists trg_rounds_timer_schedule on public.rounds;
create trigger trg_rounds_timer_schedule after insert or update of timer_ends_at, timer_notified on public.rounds
  for each row execute function public.rounds_timer_schedule();

-- Protokoll der Cron-Laeufe klein halten (taeglich mit den Termin-Erinnerungen)
create or replace function public.cron_log_cleanup()
returns void language sql security definer set search_path = public as $$
  delete from cron.job_run_details where end_time < now() - interval '3 days';
$$;
do $$
begin
  perform cron.unschedule('sg-cron-cleanup') where exists (select 1 from cron.job where jobname = 'sg-cron-cleanup');
  perform cron.schedule('sg-cron-cleanup', '30 4 * * *', 'select public.cron_log_cleanup()');
end $$;

-- jetzt gleich aufraeumen und den Dauer-Job abmelden (laeuft gerade kein Timer)
select public.cron_log_cleanup();
select public.round_timers_check();
