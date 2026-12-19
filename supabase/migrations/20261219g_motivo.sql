-- Sergio 19/12: al reservar una suelta o pass day el cliente dice el motivo (dolor, post cirugía, competición...).
alter table public.turnos add column if not exists motivo text check (motivo is null or char_length(motivo) between 1 and 60);

create or replace function public.poner_motivo(p_id uuid, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
declare t turnos;
begin
  select * into t from turnos where id = p_id;
  if t.id is null or (not es_host() and t.cliente_id is distinct from mi_cliente_id()) then raise exception 'Sesión inexistente'; end if;
  if t.del_plan then raise exception 'El motivo es para sesiones sueltas y pass day'; end if;
  update turnos set motivo = nullif(left(trim(p_motivo), 60), '') where id = p_id;
end $$;
revoke execute on function public.poner_motivo(uuid, text) from public, anon;
grant execute on function public.poner_motivo(uuid, text) to authenticated;

-- Sergio 19/12: los clientes ven el precio de sueltas y pass day (además del toallón). Protocolos y membresías siguen solo para el host.
drop policy if exists "clientes ven el toallon" on public.precios;
drop policy if exists "clientes ven precios publicos" on public.precios;
create policy "clientes ven precios publicos" on public.precios for select using (auth.uid() is not null and id ~ '^(toallon-|t-|pd($|-))');
