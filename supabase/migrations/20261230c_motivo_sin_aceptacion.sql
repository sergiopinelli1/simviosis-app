-- Sergio 30/12: la política nueva se avisa con el cartel de siempre, sin obligar a aceptar. Por eso el motivo ya no pide la aceptación antes.
create or replace function public.contar_baja(p_motivo text, p_detalle text default null, p_cliente uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare c clientes; v_desde date;
begin
  if p_cliente is not null and not es_dueno() then raise exception 'Solo para hosts'; end if;
  select * into c from clientes where id = coalesce(p_cliente, mi_cliente_id());
  if c.id is null then raise exception 'No encontramos la ficha'; end if;
  v_desde := case when c.estado = 'baja' then least((c.baja_at at time zone 'America/Argentina/Buenos_Aires')::date, case when c.protocolo is not null then c.proximo_pago end)
    when c.estado = 'activo' and c.protocolo is not null and c.proximo_pago < ahora_ar()::date then c.proximo_pago end;
  if v_desde is null then raise exception 'Tu membresía sigue activa'; end if;
  insert into bajas (cliente_id, desde, motivo, detalle, origen, socio)
    values (c.id, v_desde, p_motivo, nullif(left(trim(p_detalle), 500), ''), case when p_cliente is null then 'cliente' else 'host' end, c.protocolo is not null)
    on conflict (cliente_id, desde, origen) do update set motivo = excluded.motivo, detalle = excluded.detalle, created_at = now();
end $$;
