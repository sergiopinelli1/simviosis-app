-- Sergio 26/12: el dueño le agrega sesiones sueltas a un cliente con protocolo sin cobrárselas.
-- Es por sesión: el cliente sigue pagando su membresía y la sesión no suma en la facturación.
-- (Otra cosa es clientes.sin_cargo, que es para quien no paga nada.)
alter table public.turnos add column if not exists sin_cargo boolean not null default false;

create or replace function public.turno_sin_cargo(p_id uuid, p_si boolean) returns void
language plpgsql security definer set search_path = public as $$
declare t turnos;
begin
  if not es_dueno() then raise exception 'Solo el dueño puede cambiar si una sesión se cobra'; end if;
  select * into t from turnos where id = p_id;
  if t.id is null then raise exception 'Sesión inexistente'; end if;
  if t.del_plan then raise exception 'Esa sesión es del protocolo, no se cobra aparte'; end if;
  if t.sin_cargo = coalesce(p_si, false) then return; end if;
  update turnos set sin_cargo = coalesce(p_si, false) where id = p_id;
  perform anotar(case when p_si then 'Marcó la sesión sin cobrar' else 'Marcó la sesión para cobrar' end,
    t.nombre || ' · ' || to_char(t.fecha, 'DD/MM/YYYY') || ' ' || to_char(make_interval(mins => t.inicio), 'HH24:MI'), t.cliente_id);
end $$;
revoke execute on function public.turno_sin_cargo(uuid, boolean) from public, anon;
grant execute on function public.turno_sin_cargo(uuid, boolean) to authenticated;

-- El equipo no ve qué se cobra y qué no (igual que el motivo).
create or replace function public.equipo_turnos(p_desde date, p_cliente uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not es_equipo() then raise exception 'Solo para el equipo'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(t) - 'motivo' - 'created_by' - 'sin_cargo' order by t.fecha, t.inicio), '[]'::jsonb)
    from turnos t where t.fecha >= p_desde and (p_cliente is null or t.cliente_id = p_cliente));
end $$;
