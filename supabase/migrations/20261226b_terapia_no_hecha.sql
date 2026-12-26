-- Sergio 26/12: vino, pero no hizo alguna terapia. El host la saca de la sesión y elige si le queda libre esa semana o no.
-- La sesión sigue contando una vez; la terapia sacada deja de sumar minutos en su evolución y en Números.
-- no_hechas: [{ i: lugar en la sesión original, paso, libre: id en libres o null }]
alter table public.turnos add column if not exists no_hechas jsonb not null default '[]'::jsonb;

-- p_i es el lugar de la terapia en la sesión original (desde 0). p_sacar false = volver a ponerla.
create or replace function public.terapia_no_hecha(p_id uuid, p_i int, p_sacar boolean, p_libre boolean default false) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare t turnos; v_todos jsonb := '[]'::jsonb; v_no jsonb; v_uno jsonb; v_pasos jsonb; v_tramos jsonb; v_libre uuid; v_motivo text; j int := 0; n int;
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  select * into t from turnos where id = p_id;
  if t.id is null then raise exception 'Sesión inexistente'; end if;
  perform trabar_dia(t.fecha);
  select * into t from turnos where id = p_id for update;
  if t.id is null then raise exception 'Sesión inexistente'; end if;
  if t.estado not in ('asistio', 'reservado') or (t.estado = 'reservado' and minutos_hasta(t.fecha, t.inicio) > 0) then
    raise exception 'Solo se puede en una sesión a la que vino';
  end if;

  -- Rearma la sesión original intercalando lo que se había sacado.
  v_no := t.no_hechas;
  n := jsonb_array_length(t.pasos) + jsonb_array_length(v_no);
  for k in 0 .. n - 1 loop
    select x->'paso' into v_uno from jsonb_array_elements(v_no) x where (x->>'i')::int = k;
    if v_uno is null then v_uno := t.pasos->j; j := j + 1; end if;
    v_todos := v_todos || jsonb_build_array(v_uno);
  end loop;
  if p_i is null or p_i < 0 or p_i >= n then raise exception 'Esa terapia no es de la sesión'; end if;
  select x into v_uno from jsonb_array_elements(v_no) x where (x->>'i')::int = p_i;

  if p_sacar then
    if v_uno is not null then return t; end if;
    if jsonb_array_length(t.pasos) < 2 then raise exception 'Es la única terapia de la sesión: si no la hizo, marcá "No vino" o eliminá la sesión'; end if;
    if p_libre then
      if not t.del_plan then raise exception 'Solo las terapias de un día del protocolo quedan libres'; end if;
      if semana(t.fecha) < semana(ahora_ar()::date) then raise exception 'Esa semana ya terminó: la terapia no puede quedar libre'; end if;
      insert into libres (cliente_id, semana, paso, origen) values (t.cliente_id, semana(t.fecha), v_todos->p_i, t.id) returning id into v_libre;
    end if;
    v_no := v_no || jsonb_build_array(jsonb_build_object('i', p_i, 'paso', v_todos->p_i, 'libre', v_libre));
  else
    if v_uno is null then return t; end if;
    if v_uno->>'libre' is not null then
      if exists (select 1 from libres where id = (v_uno->>'libre')::uuid and usado_en is not null) then
        raise exception 'Ya reservó esa terapia libre: primero eliminá esa otra sesión';
      end if;
      delete from libres where id = (v_uno->>'libre')::uuid;
    end if;
    select coalesce(jsonb_agg(x), '[]'::jsonb) into v_no from jsonb_array_elements(v_no) x where (x->>'i')::int <> p_i;
  end if;

  -- Los horarios de las demás no se corren: quedan como estaban en la agenda.
  select jsonb_agg(s.x order by s.o), jsonb_agg(m.x order by s.o) into v_pasos, v_tramos
    from jsonb_array_elements(v_todos) with ordinality s(x, o)
    join jsonb_array_elements(armar_tramos(v_todos, t.inicio)) with ordinality m(x, o) on m.o = s.o
    where not exists (select 1 from jsonb_array_elements(v_no) q where (q->>'i')::int = s.o - 1);
  if not p_sacar then
    v_motivo := chequear(t.fecha, v_tramos, t.id);
    if v_motivo like '% completo' then raise exception 'Ese lugar ya lo ocupó otra persona (%)', v_motivo; end if;
  end if;
  update turnos set pasos = v_pasos, tramos = v_tramos, no_hechas = v_no where id = t.id returning * into t;
  perform anotar(case when p_sacar then 'Sacó una terapia que no hizo' else 'Volvió a poner una terapia' end,
    (v_todos->p_i->>'label') || case when p_libre and p_sacar then ' (queda libre)' else '' end || ' · ' || t.nombre || ' · '
      || to_char(t.fecha, 'DD/MM/YYYY') || ' ' || to_char(make_interval(mins => t.inicio), 'HH24:MI'), t.cliente_id);
  return t;
end $$;
revoke execute on function public.terapia_no_hecha(uuid, int, boolean, boolean) from public, anon;
grant execute on function public.terapia_no_hecha(uuid, int, boolean, boolean) to authenticated;

-- Si se le sacó una terapia es porque vino: para marcar "No vino" primero hay que volver a ponerla.
create or replace function public.marcar_turno(p_id uuid, p_estado text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  if p_estado not in ('reservado', 'asistio', 'ausente') then raise exception 'Estado inválido'; end if;
  if p_estado = 'ausente' and exists (select 1 from turnos where id = p_id and no_hechas <> '[]'::jsonb) then
    raise exception 'A esta sesión le sacaste una terapia: volvé a ponerla antes de marcar que no vino';
  end if;
  update turnos set estado = p_estado where id = p_id and estado <> 'cancelado';
end $$;
