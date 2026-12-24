-- Sergio 24/12: el dueño puede dar y mover sesiones a cualquier hora (también de noche, al mediodía y los domingos).
-- Solo el dueño: clientes y resto del equipo siguen con el horario de siempre. Cupos y bloqueos valen para todos.
-- Una sesión puede pasar la medianoche (fin > 1440): los cupos miran también el día anterior y el siguiente.
create or replace function public.chequear(p_fecha date, p_tramos jsonb, p_ignorar uuid default null) returns text
language plpgsql stable security definer set search_path = public as $$
declare
  a int; z int; tr jsonb; r text; cap int; carga int; nombre_r text;
  -- "Ya lo hice" busca la hora sola: ahí también el dueño va por el horario normal.
  v_libre boolean := es_dueno() and coalesce(current_setting('simviosis.horario', true), '') <> '1';
begin
  if (not v_libre and cardinality(franjas(p_fecha)) = 0)
     or exists (select 1 from bloqueos where fecha = p_fecha and dia_entero) then
    return 'cerrado';
  end if;
  a := (p_tramos->0->>'start')::int;
  z := (p_tramos->-1->>'end')::int;
  if a < 0 or a >= 1440
     or (not v_libre and not exists (select 1 from unnest(franjas(p_fecha)) f where a >= lower(f) and z <= upper(f))) then
    return 'fuera de horario';
  end if;
  for tr in select * from jsonb_array_elements(p_tramos) loop
    for r in select * from jsonb_array_elements_text(tr->'res') loop
      select cupo, corto into cap, nombre_r from recursos where id = r;
      if cap is null then return 'equipo desconocido'; end if;
      if exists (select 1 from bloqueos b where b.fecha between p_fecha and p_fecha + 1 and not b.dia_entero
                 and (b.recurso = 'all' or b.recurso = r)
                 and b.inicio + (b.fecha - p_fecha) * 1440 < (tr->>'end')::int
                 and b.fin + (b.fecha - p_fecha) * 1440 > (tr->>'start')::int) then
        return nombre_r || ' bloqueado';
      end if;
      -- Ocupación máxima del equipo dentro del tramo.
      with seg as (
        select greatest((x->>'start')::int + d.m, (tr->>'start')::int) s, least((x->>'end')::int + d.m, (tr->>'end')::int) e
        from turnos t cross join lateral (select (t.fecha - p_fecha) * 1440 m) d, jsonb_array_elements(t.tramos) x
        where t.fecha between p_fecha - 1 and p_fecha + 1 and t.estado <> 'cancelado' and t.id is distinct from p_ignorar
          and x->'res' ? r
          and (x->>'start')::int + d.m < (tr->>'end')::int and (x->>'end')::int + d.m > (tr->>'start')::int
      )
      select coalesce(max((select count(*) from seg s2 where s2.s <= p.s and s2.e > p.s)), 0)
        into carga from seg p;
      if carga + 1 > cap then return nombre_r || ' completo'; end if;
    end loop;
  end loop;
  return null;
end $$;
revoke execute on function public.chequear(date, jsonb, uuid) from public, anon, authenticated;

create or replace function public.cargar_hecha(
  p_oferta text, p_fecha date, p_inicio int, p_cliente uuid default null, p_omitir int[] default '{}'
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare t turnos; v int; v_err text := 'No encontramos un horario libre para cargarla';
begin
  if p_inicio is not null and minutos_hasta(p_fecha, p_inicio) > 0 then raise exception 'Elegí un día y una hora que ya pasaron'; end if;
  if p_fecha > ahora_ar()::date then raise exception 'Elegí un día que ya pasó'; end if;
  if not es_host() and p_fecha < ahora_ar()::date - 14 then raise exception 'Podés cargar sesiones de las últimas 2 semanas'; end if;
  perform set_config('simviosis.hecha', '1', true);
  if p_inicio is not null then
    t := reservar(p_oferta, p_fecha, p_inicio, p_cliente, p_omitir);
  else
    -- Sergio 20/12: el cliente solo toca "Ya lo hice" (hoy): buscamos el último horario válido que ya empezó.
    v := case when p_fecha < ahora_ar()::date then 1430 else (extract(hour from ahora_ar()) * 60 + extract(minute from ahora_ar()))::int / 10 * 10 end;
    perform set_config('simviosis.horario', '1', true);
    while v >= 360 and t.id is null loop
      begin
        t := reservar(p_oferta, p_fecha, v, p_cliente, p_omitir);
      exception when others then v_err := sqlerrm; end;
      v := v - 10;
    end loop;
    perform set_config('simviosis.horario', '', true);
    if t.id is null then perform set_config('simviosis.hecha', '', true); raise exception '%', v_err; end if;
  end if;
  perform set_config('simviosis.hecha', '', true);
  update turnos set estado = 'asistio' where id = t.id returning * into t;
  return t;
end $$;
revoke execute on function public.cargar_hecha(text, date, int, uuid, int[]) from public, anon;
grant execute on function public.cargar_hecha(text, date, int, uuid, int[]) to authenticated;

-- Sergio 24/12: las sesiones que el dueño da fuera de horario no entran en las estadísticas (Números).
-- Queda marcado en la sesión al darla o moverla, así no cambia si después se abre o cierra un horario extra.
alter table public.turnos add column if not exists fuera_horario boolean not null default false;
create or replace function public.marcar_fuera_horario() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.fuera_horario := not exists (select 1 from unnest(franjas(new.fecha)) f where new.inicio >= lower(f) and new.fin <= upper(f));
  return new;
end $$;
revoke execute on function public.marcar_fuera_horario() from public, anon, authenticated;
drop trigger if exists marcar_fuera_horario on public.turnos;
create trigger marcar_fuera_horario before insert or update of fecha, inicio, fin on public.turnos
  for each row execute function public.marcar_fuera_horario();
