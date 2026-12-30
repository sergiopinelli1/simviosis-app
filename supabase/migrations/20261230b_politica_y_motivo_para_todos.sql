-- Sergio 30/12: la política nueva y el motivo de baja van para todos, también los clientes que ya estaban.
-- A qué se dedica sigue siendo solo para quien se registra de acá en más.

-- El cliente que ya estaba acepta la política nueva al entrar. La fecha de su primera aceptación no se toca.
alter table public.clientes add column if not exists acepto_version_at timestamptz;
create or replace function public.aceptar_legales(p_version text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(trim(p_version), '') = '' then raise exception 'Versión inválida'; end if;
  update clientes set acepto_version = left(trim(p_version), 20), acepto_version_at = now() where user_id = auth.uid();
end $$;
revoke execute on function public.aceptar_legales(text) from public, anon;
grant execute on function public.aceptar_legales(text) to authenticated;

-- El cliente cuenta el motivo después de aceptar la política; el dueño lo puede anotar de cualquiera.
create or replace function public.contar_baja(p_motivo text, p_detalle text default null, p_cliente uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare c clientes; v_desde date;
begin
  if p_cliente is not null and not es_dueno() then raise exception 'Solo para hosts'; end if;
  select * into c from clientes where id = coalesce(p_cliente, mi_cliente_id());
  if c.id is null then raise exception 'No encontramos la ficha'; end if;
  if p_cliente is null and c.acepto_version is null then raise exception 'Primero aceptá la política de privacidad'; end if;
  v_desde := case when c.estado = 'baja' then least((c.baja_at at time zone 'America/Argentina/Buenos_Aires')::date, case when c.protocolo is not null then c.proximo_pago end)
    when c.estado = 'activo' and c.protocolo is not null and c.proximo_pago < ahora_ar()::date then c.proximo_pago end;
  if v_desde is null then raise exception 'Tu membresía sigue activa'; end if;
  insert into bajas (cliente_id, desde, motivo, detalle, origen, socio)
    values (c.id, v_desde, p_motivo, nullif(left(trim(p_detalle), 500), ''), case when p_cliente is null then 'cliente' else 'host' end, c.protocolo is not null)
    on conflict (cliente_id, desde, origen) do update set motivo = excluded.motivo, detalle = excluded.detalle, created_at = now();
end $$;

-- Al borrar la cuenta la respuesta es opcional y queda sin nombre, así que vale para todos.
create or replace function public.cerrar_mi_cuenta(p_motivo text default null, p_detalle text default null) returns void
language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  select * into c from clientes where id = mi_cliente_id();
  if c.id is not null and p_motivo is not null then
    insert into bajas (desde, motivo, detalle, origen, socio)
      values (ahora_ar()::date, p_motivo, nullif(left(trim(p_detalle), 500), ''), 'cuenta', c.protocolo is not null and c.estado in ('activo', 'baja'));
  end if;
  perform borrar_mi_cuenta();
end $$;
