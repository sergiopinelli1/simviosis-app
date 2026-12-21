-- Sergio 21/12: avisar también los cambios y cancelaciones.
-- · Cliente cancela o cambia → notificación a los hosts.
-- · Host mueve, cancela o elimina una sesión que venía → el cliente lo ve en su Inicio (tabla avisos) y,
--   si activó los avisos, le llega la notificación.
create table if not exists public.avisos (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references public.clientes(id) on delete cascade,
  tipo text not null check (tipo in ('movida', 'cancelada')),
  nombre text not null,
  fecha_antes date not null,
  inicio_antes int not null,
  fecha date,
  inicio int,
  visto_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists avisos_cliente on public.avisos (cliente_id) where visto_at is null;
alter table public.avisos enable row level security;
drop policy if exists "ver avisos" on public.avisos;
create policy "ver avisos" on public.avisos for select using (cliente_id = public.mi_cliente_id());

create or replace function public.aviso_visto(p_id uuid) returns void
language sql security definer set search_path = public as $$
  update avisos set visto_at = now() where id = p_id and cliente_id = mi_cliente_id() and visto_at is null
$$;
revoke execute on function public.aviso_visto(uuid) from public, anon;
grant execute on function public.aviso_visto(uuid) to authenticated;

create or replace function public.avisar_cambio() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_host boolean; v_tipo text; v_quien text; c clientes;
begin
  -- Sin usuario (tareas automáticas o SQL a mano) o sesión que ya pasó o no estaba reservada: nada que avisar.
  if auth.uid() is null or old.estado <> 'reservado' or minutos_hasta(old.fecha, old.inicio) < 0 then return null; end if;
  if tg_op = 'DELETE' then v_tipo := 'cancelada';
  elsif new.estado = 'cancelado' then v_tipo := 'cancelada';
  elsif new.estado = 'reservado' and (new.fecha, new.inicio) is distinct from (old.fecha, old.inicio) then v_tipo := 'movida';
  else return null; end if;

  v_host := es_host();
  select * into c from clientes where id = old.cliente_id;
  -- Un aviso que falla nunca frena el cambio de la sesión.
  if v_host then
    -- Al dar de baja o borrar a alguien no se le avisa sesión por sesión; tampoco al host por las suyas.
    if c.id is null or c.estado = 'baja' or c.user_id is not distinct from auth.uid() then return null; end if;
    begin
      insert into avisos (cliente_id, tipo, nombre, fecha_antes, inicio_antes, fecha, inicio)
      values (old.cliente_id, v_tipo, old.nombre, old.fecha, old.inicio,
              case when v_tipo = 'movida' then new.fecha end, case when v_tipo = 'movida' then new.inicio end);
    exception when others then null;
    end;
  end if;
  begin
    if v_host and not exists (select 1 from push_suscripciones where cliente_id = old.cliente_id) then return null; end if;
    if not v_host and not exists (select 1 from push_hosts) then return null; end if;
    v_quien := coalesce(nullif(trim(c.nombre), ''), 'Un cliente');
    perform net.http_post(
      url := 'https://rzkxnjzuyiuunkgodhln.supabase.co/functions/v1/recordatorios',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-key', recordatorios_clave()),
      body := jsonb_build_object('tipo', 'cambio', 'para', case when v_host then 'cliente' else 'host' end, 'que', v_tipo,
        'turno', old.id, 'cliente', old.cliente_id, 'quien', v_quien, 'nombre', old.nombre,
        'fecha_antes', old.fecha, 'inicio_antes', old.inicio,
        'fecha', case when v_tipo = 'movida' then new.fecha end, 'inicio', case when v_tipo = 'movida' then new.inicio end),
      timeout_milliseconds := 10000);
  exception when others then null;
  end;
  return null;
end $$;
revoke execute on function public.avisar_cambio() from public, anon, authenticated;
drop trigger if exists avisar_cambio on public.turnos;
create trigger avisar_cambio after update of estado, fecha, inicio or delete on public.turnos
  for each row execute function public.avisar_cambio();

-- Reglas de Sergio 21/12: reservar solo dentro de la membresía y sin sesiones libres de más al cancelar.
create or replace function public.reservar(
  p_oferta text, p_fecha date, p_inicio int,
  p_cliente uuid default null, p_omitir int[] default '{}', p_libre uuid default null
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare
  v_host boolean := es_host();
  cid uuid := coalesce(case when v_host then p_cliente end, mi_cliente_id());
  c clientes; o ofertas; l libres; v_ks text[];
  v_src jsonb; v_bloque text;
  v_pasos jsonb; v_omitidos jsonb := '[]'::jsonb; v_tramos jsonb; v_plan boolean; v_motivo text; t turnos; v_nombre text; v_max int; v_pi date;
begin
  select * into c from clientes where id = cid;
  if c.id is null then raise exception 'No encontramos la ficha del cliente'; end if;
  if c.estado <> 'activo' then raise exception 'La cuenta todavía no está habilitada para reservar'; end if;
  if c.protocolo is not null and c.proximo_pago is not null and c.proximo_pago < ahora_ar()::date then
    raise exception 'Membresía vencida: hay que registrar el pago para volver a reservar';
  end if;
  -- Sergio 21/12: solo dentro de su membresía. Al registrar el pago (también por adelantado) se habilitan las fechas siguientes.
  if c.protocolo is not null and c.proximo_pago is not null and p_fecha > c.proximo_pago then
    raise exception 'La membresía vence el %: para reservar después de esa fecha hay que registrar el próximo pago', to_char(c.proximo_pago, 'DD/MM');
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 and coalesce(current_setting('simviosis.hecha', true), '') <> '1' then raise exception 'Ese horario ya pasó'; end if;

  if p_libre is not null then
    select * into l from libres where id = p_libre and cliente_id = cid and usado_en is null for update;
    if l.id is null then raise exception 'Esa terapia libre ya no está disponible'; end if;
    if semana(p_fecha) <> l.semana then raise exception 'La terapia libre se usa en la misma semana'; end if;
    v_pasos := jsonb_build_array(l.paso); v_plan := false;
    v_nombre := (l.paso->>'label') || ' · libre de tu día';
  elsif p_oferta ~ '^extra-[0-9]+$' then
    -- Sesión libre semanal incluida en el protocolo: una por semana cada una, no se acumula.
    if c.protocolo is null then raise exception 'No tenés sesiones libres incluidas'; end if;
    v_src := coalesce(c.extras, (select extras from protocolos where id = c.protocolo)) -> substring(p_oferta from 7)::int;
    if v_src is null then raise exception 'Esa sesión libre no existe'; end if;
    if exists (select 1 from turnos where cliente_id = cid and oferta_id = p_oferta and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) then
      raise exception 'Ya usaste esa sesión libre esa semana';
    end if;
    v_pasos := jsonb_build_array(v_src); v_plan := false;
    v_nombre := (v_src->>'label') || ' · libre de la semana';
  else
    if p_oferta ~ '^mio-[0-9]+$' then
      -- Día del protocolo personal que armó el host.
      if c.bloques is null or c.protocolo is null then raise exception 'No tenés un protocolo personal'; end if;
      v_src := c.bloques -> substring(p_oferta from 5)::int;
      if v_src is null then raise exception 'Ese día de tu protocolo no existe'; end if;
      v_plan := true; v_bloque := v_src->>'name'; v_src := v_src->'steps';
    elsif p_oferta ~ '^combo:[a-z]+(,[a-z]+)+$' then
      -- Varias terapias sueltas juntas, en el orden elegido (Sergio 18/12).
      v_ks := string_to_array(substring(p_oferta from 7), ',');
      if cardinality(v_ks) > 6 or (select count(distinct k) from unnest(v_ks) k) <> cardinality(v_ks)
         or (select count(*) from unnest(v_ks) k join ofertas o2 on o2.id = 't-' || k and o2.protocolo_id is null) <> cardinality(v_ks) then
        raise exception 'Combinación de terapias inválida';
      end if;
      select jsonb_agg(e.x order by u.i, e.j) into v_src
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k
        cross join lateral jsonb_array_elements(o2.pasos) with ordinality e(x, j);
      select string_agg(o2.nombre, ' + ' order by u.i) into v_nombre
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k;
      v_plan := false;
    else
      select * into o from ofertas where id = p_oferta;
      if o.id is null then raise exception 'Terapia inexistente'; end if;
      v_plan := o.protocolo_id is not null;
      if v_plan and o.protocolo_id is distinct from c.protocolo then raise exception 'Ese día no es de tu protocolo'; end if;
      v_src := o.pasos; v_bloque := o.bloque;
    end if;
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_pasos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where not ((i - 1)::int = any(p_omitir));
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_omitidos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where (i - 1)::int = any(p_omitir);
    if jsonb_array_length(v_pasos) = 0 then raise exception 'Elegí al menos una terapia'; end if;
    if jsonb_array_length(v_omitidos) > 0 and not v_plan then raise exception 'Solo se pueden destildar terapias de un día del protocolo'; end if;
    v_nombre := case when v_plan then coalesce(nullif(trim(c.protocolo_nombre), ''), (select p.nombre from protocolos p where id = c.protocolo)) || ' · ' || v_bloque else coalesce(o.nombre, v_nombre) end;
  end if;

  perform trabar_dia(p_fecha);
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if v_plan and c.acumula is not null then
    -- Sergio 19/12: cliente que puede acumular: tope por período de 30 días en vez de por semana.
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya usaste las % sesiones de ese mes', c.acumula;
    end if;
  elsif v_plan and (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
               and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya usaste las % sesiones de esa semana', v_max;
  end if;
  -- Sergio 19/12: cada día del protocolo una vez por semana y como máximo una sesión del protocolo por día.
  if v_plan and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya tenés una sesión de tu protocolo ese día';
  end if;
  -- La regla del día repetido aplica si el protocolo tiene al menos tantos días como sesiones por semana
  -- (las membresías de una sola terapia tienen un único bloque que se repite).
  if v_plan and c.acumula is null and bloques_protocolo(cid, p_oferta) >= v_max and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
                        and oferta_id = p_oferta and semana(fecha) = semana(p_fecha)) then
    raise exception '% ya está reservado esa semana', v_bloque;
  end if;
  v_tramos := armar_tramos(v_pasos, p_inicio);
  -- Sergio 19/12: una persona no puede tener dos sesiones superpuestas.
  if exists (select 1 from turnos where cliente_id = cid and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya tenés otra sesión en ese horario';
  end if;
  v_motivo := chequear(p_fecha, v_tramos);
  if v_motivo is not null then raise exception 'Ese horario ya no está disponible (%)', v_motivo; end if;

  insert into turnos (cliente_id, fecha, inicio, fin, oferta_id, nombre, del_plan, pasos, tramos)
  values (cid, p_fecha, p_inicio, (v_tramos->-1->>'end')::int, coalesce(p_oferta, 'libre'), v_nombre, v_plan, v_pasos, v_tramos)
  returning * into t;

  if l.id is not null then update libres set usado_en = t.id where id = l.id; end if;
  insert into libres (cliente_id, semana, paso, origen)
    select cid, semana(p_fecha), x, t.id from jsonb_array_elements(v_omitidos) x;
  return t;
end $$;

create or replace function public.mover_turno(p_id uuid, p_fecha date, p_inicio int) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare v_host boolean := es_host(); t turnos; v_tramos jsonb; v_motivo text; v_max int; c clientes; v_pi date;
begin
  select * into t from turnos where id = p_id;
  if t.id is null or (not v_host and t.cliente_id is distinct from mi_cliente_id()) then raise exception 'Sesión inexistente'; end if;
  if t.estado <> 'reservado' and not v_host then raise exception 'Esa sesión ya no se puede cambiar'; end if;
  if not v_host and minutos_hasta(t.fecha, t.inicio) < 120 then
    raise exception 'Faltan menos de 2 horas: ya no se puede cambiar';
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 then raise exception 'Ese horario ya pasó'; end if;
  select * into c from clientes where id = t.cliente_id;
  -- Sergio 21/12: solo dentro de su membresía.
  if c.protocolo is not null and c.proximo_pago is not null and p_fecha > c.proximo_pago then
    raise exception 'La membresía vence el %: para pasarla a después de esa fecha hay que registrar el próximo pago', to_char(c.proximo_pago, 'DD/MM');
  end if;
  -- Las libres se usan en su semana y las incluidas en el protocolo son una por semana.
  if exists (select 1 from libres where usado_en = t.id and semana <> semana(p_fecha)) then
    raise exception 'La terapia libre se usa en la misma semana';
  end if;
  if t.oferta_id ~ '^extra-[0-9]+$' and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id
      and oferta_id = t.oferta_id and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) then
    raise exception 'Esa sesión libre ya está usada esa semana';
  end if;
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if t.del_plan and c.acumula is not null then
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya hay % sesiones en ese mes', c.acumula;
    end if;
  elsif t.del_plan and semana(p_fecha) <> semana(t.fecha) and (select count(*) from turnos where cliente_id = t.cliente_id
      and del_plan and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya hay % sesiones en esa semana', v_max;
  end if;
  if t.del_plan and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya hay una sesión del protocolo ese día';
  end if;
  if t.del_plan and c.acumula is null and bloques_protocolo(t.cliente_id, t.oferta_id) >= v_max and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and oferta_id = t.oferta_id and semana(fecha) = semana(p_fecha)) then
    raise exception 'Ese día del protocolo ya está reservado esa semana';
  end if;
  perform trabar_dia(least(p_fecha, t.fecha));
  perform trabar_dia(greatest(p_fecha, t.fecha));
  v_tramos := armar_tramos(t.pasos, p_inicio);
  if exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya hay otra sesión suya en ese horario';
  end if;
  v_motivo := chequear(p_fecha, v_tramos, t.id);
  if v_motivo is not null then raise exception 'No entra en ese horario (%)', v_motivo; end if;
  update turnos set fecha = p_fecha, inicio = p_inicio, fin = (v_tramos->-1->>'end')::int, tramos = v_tramos
    where id = p_id returning * into t;
  return t;
end $$;

create or replace function public.cancelar_turno(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_host boolean := es_host(); t turnos;
begin
  select * into t from turnos where id = p_id;
  if t.id is null or (not v_host and t.cliente_id is distinct from mi_cliente_id()) then raise exception 'Turno inexistente'; end if;
  if not v_host and (t.estado <> 'reservado' or minutos_hasta(t.fecha, t.inicio) < 120) then
    raise exception 'Faltan menos de 2 horas: ya no se puede cancelar';
  end if;
  -- Sergio 21/12: si cancela el día, se cancela también la sesión libre que salió de ahí.
  -- Si el cliente ya la hizo (o le falta menos de 2 horas), esa pasa a contar como la sesión de su plan.
  if not v_host then
    update turnos set del_plan = true where id in (select usado_en from libres where origen = p_id)
      and estado <> 'cancelado' and (estado <> 'reservado' or minutos_hasta(fecha, inicio) < 120);
  end if;
  update turnos set estado = 'cancelado' where id in (select usado_en from libres where origen = p_id)
    and estado = 'reservado' and not del_plan and minutos_hasta(fecha, inicio) >= 0;
  update turnos set estado = 'cancelado' where id = p_id;
  update libres set usado_en = null where usado_en = p_id;
  delete from libres where origen = p_id;
end $$;

create or replace function public.eliminar_turno(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  update turnos set estado = 'cancelado' where id in (select usado_en from libres where origen = p_id)
    and estado = 'reservado' and minutos_hasta(fecha, inicio) >= 0;
  update libres set usado_en = null where usado_en = p_id;
  delete from turnos where id = p_id;
end $$;
