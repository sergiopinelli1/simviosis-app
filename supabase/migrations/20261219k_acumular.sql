-- Sergio 19/12: por cliente, el host puede permitir acumular: un total de sesiones del plan por
-- período de 30 días (alineado con su vencimiento) en vez del máximo semanal. Sigue 1 por día.
alter table public.clientes add column if not exists acumula int check (acumula between 1 and 62);
create or replace function public.periodo_inicio(p_vence date, p_fecha date) returns date
language sql stable as $$
  select case when p_vence is null then date_trunc('month', p_fecha)::date
              else p_vence + 30 * floor((p_fecha - p_vence)::numeric / 30)::int end
$$;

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
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 then raise exception 'Ese horario ya pasó'; end if;

  if p_libre is not null then
    select * into l from libres where id = p_libre and cliente_id = cid and usado_en is null for update;
    if l.id is null then raise exception 'Esa terapia libre ya no está disponible'; end if;
    if semana(p_fecha) <> l.semana then raise exception 'La terapia libre se usa en la misma semana'; end if;
    v_pasos := jsonb_build_array(l.paso); v_plan := false;
    v_nombre := (l.paso->>'label') || ' · libre de tu bloque';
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
      if v_plan and o.protocolo_id is distinct from c.protocolo then raise exception 'Ese bloque no es de tu protocolo'; end if;
      v_src := o.pasos; v_bloque := o.bloque;
    end if;
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_pasos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where not ((i - 1)::int = any(p_omitir));
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_omitidos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where (i - 1)::int = any(p_omitir);
    if jsonb_array_length(v_pasos) = 0 then raise exception 'Elegí al menos una terapia del bloque'; end if;
    if jsonb_array_length(v_omitidos) > 0 and not v_plan then raise exception 'Solo se pueden destildar terapias de un bloque'; end if;
    v_nombre := case when v_plan then (select p.nombre from protocolos p where id = c.protocolo) || ' · ' || v_bloque else coalesce(o.nombre, v_nombre) end;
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
