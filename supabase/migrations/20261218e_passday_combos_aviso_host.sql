-- Pass day, varias terapias sueltas juntas y aviso al host de cada reserva (Sergio 18/12).
insert into public.ofertas (id, protocolo_id, nombre, bloque, pasos, orden) values
  ('pd-cam', null, 'Pass day con cámara', null, '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70},{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"crio","label":"Crioterapia","res":["crio"],"min":5}]'::jsonb, 40),
  ('pd-cam-c', null, 'Pass day con cámara · final contraste', null, '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70},{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20},{"k":"contraste","label":"Contraste","res":["sauna","crio"],"min":25}]'::jsonb, 41),
  ('pd', null, 'Pass day sin cámara', null, '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"crio","label":"Crioterapia","res":["crio"],"min":5}]'::jsonb, 42),
  ('pd-c', null, 'Pass day sin cámara · final contraste', null, '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20},{"k":"contraste","label":"Contraste","res":["sauna","crio"],"min":25}]'::jsonb, 43)
on conflict (id) do update set nombre = excluded.nombre, pasos = excluded.pasos, orden = excluded.orden;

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
  v_pasos jsonb; v_omitidos jsonb := '[]'::jsonb; v_tramos jsonb; v_plan boolean; v_motivo text; t turnos; v_nombre text; v_max int;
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
  if v_plan and (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
               and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya usaste las % sesiones de esa semana', v_max;
  end if;
  v_tramos := armar_tramos(v_pasos, p_inicio);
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

-- Aviso al host cuando un cliente reserva (Sergio 18/12).
create table if not exists public.push_hosts (
  endpoint text primary key,
  email text not null,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);
alter table public.push_hosts enable row level security;

create or replace function public.guardar_push_host(p_endpoint text, p_p256dh text, p_auth text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  insert into push_hosts (endpoint, email, p256dh, auth) values (p_endpoint, mi_email(), p_p256dh, p_auth)
  on conflict (endpoint) do update set email = excluded.email, p256dh = excluded.p256dh, auth = excluded.auth;
end $$;

create or replace function public.avisar_reserva() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if es_host() or not exists (select 1 from push_hosts) then return new; end if;
  begin
    perform net.http_post(
      url := 'https://rzkxnjzuyiuunkgodhln.supabase.co/functions/v1/recordatorios',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-key', recordatorios_clave()),
      body := jsonb_build_object('tipo', 'reserva', 'turno', new.id),
      timeout_milliseconds := 10000);
  exception when others then null; -- el aviso nunca frena la reserva
  end;
  return new;
end $$;
revoke execute on function public.avisar_reserva() from public, anon, authenticated;
drop trigger if exists avisar_reserva on public.turnos;
create trigger avisar_reserva after insert on public.turnos for each row execute function public.avisar_reserva();
