-- Textos que el host edita y ven los clientes (Sergio 18/12): "Antes de venir" (reglas e higiene).
-- Formato simple: una línea que empieza con "# " es un título; cada otra línea es un punto de la lista.
create table if not exists public.textos (
  id text primary key,
  contenido text not null,
  actualizado_at timestamptz not null default now()
);
alter table public.textos enable row level security;
create policy "textos visibles" on public.textos for select using (auth.uid() is not null);
create policy "host carga textos" on public.textos for insert with check (es_host());
create policy "host edita textos" on public.textos for update using (es_host()) with check (es_host());
insert into public.textos (id, contenido) values ('antes_de_venir', $t$Guatemala 5779, Palermo. Se ingresa únicamente con reserva y turno.

# Higiene
Las terapias se hacen sin maquillaje ni cremas corporales: en algunas por higiene y en otras por la efectividad de la terapia y el cuidado del cuerpo.
Podés ducharte en el lugar (la ducha está incluida en todos los servicios) o traer productos desmaquillantes.

# Qué traer
Traje de baño, bikini o conjunto deportivo.
Un par de ojotas.

# Servicio de toallón
Las sesiones sueltas y el pass day incluyen toalla o bata.
Las membresías y protocolos no la incluyen: podés traer la tuya o sumar el toallón.
Toallón por día: $3.500.
Toallón por mes: $40.000 (se abona por mes e incluye todas tus sesiones).

# Cámara hiperbárica
Podés entrar vestido, sin calzado y sin objetos punzantes: collares, anillos, relojes, hebillas.
Podés entrar con el celular, otros dispositivos o un libro.

# Importante
La primera vez firmás un consentimiento con declaración jurada de que tenés apto médico o electrocardiograma con indicación médica cardiovascular.
Cada terapia tiene un tiempo definido para que haga efecto. En los protocolos no se hacen todas las terapias el mismo día: el estímulo se distribuye en la semana.
Nuestro equipo configura y maneja los equipos. Cuando te familiarices con las terapias, decidís si lo configurás vos o si te seguimos asistiendo.$t$)
on conflict (id) do nothing;
