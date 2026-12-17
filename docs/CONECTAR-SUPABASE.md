# Poner en marcha la app con Supabase

La app real está en `app/` y se publica en
**https://sergiopinelli1.github.io/simviosis-app/app/** (la demo vieja sigue en la raíz).

## 1. Crear las tablas (una sola vez)
1. En Supabase, abrí tu proyecto → **SQL Editor** → **New query**.
2. Abrí [`supabase/schema.sql`](../supabase/schema.sql), tocá el botón de copiar (“Copy raw file”) y pegalo en el editor.
3. Tocá **Run**. Tiene que decir “Success. No rows returned”.

## 2. Configurar el ingreso
1. **Authentication → URL Configuration**
   - *Site URL*: `https://sergiopinelli1.github.io/simviosis-app/app/`
   - *Redirect URLs*: agregá la misma dirección.
2. **Authentication → Emails → Magic Link** (plantilla): agregá esta línea al texto del mail, así llega un código para escribir en la app:
   `<p>Tu código: <b>{{ .Token }}</b></p>`

3. **Authentication → Sign In / Providers → Email**: apagá **Confirm email** y guardá. Así la gente entra con mail y contraseña sin esperar ningún mail.

## 3. Conectar la app
1. En Supabase: **Project Settings → API** (o **Data API**). Copiá la *Project URL* y la clave *anon public* (o *publishable*).
   No uses nunca la clave *service_role* ni *secret*.
2. En GitHub abrí [`app/config.js`](../app/config.js), tocá el lápiz ✏️, pegá los dos valores entre las comillas y tocá **Commit changes**.
3. En 1 o 2 minutos la app queda andando.

## 4. Primer ingreso (dueño)
Entrá a la app con tu mail, completá tus datos y tocá **Activar panel de host**. Solo funciona para la primera persona; después los hosts se suman desde **Equipo**.

## Para que entren los clientes
El mail que manda Supabase de fábrica solo llega a los miembros del equipo de Supabase y pocas veces por hora. Para clientes hay dos caminos (gratis):
- **Google**: crear un “OAuth client” en Google Cloud y pegarlo en Supabase → Authentication → Providers → Google. Después poner `google: true` en `app/config.js`.
- **Mail propio (SMTP)**: Brevo o Resend tienen plan gratis. Se configura en Supabase → Authentication → Emails → SMTP Settings.

## Instalar en el celular
- iPhone: abrir el link en Safari → Compartir → **Agregar a inicio**.
- Android: abrir en Chrome → menú ⋮ → **Instalar app**.

## Para desarrolladores
- `app/app.src.html` es la interfaz; `node app/build.js` genera `app/index.html` (mete `demo/engine.js`).
- `supabase/schema.sql` tiene tablas, reglas (cupos, horarios, bloqueos, 3 sesiones por semana, membresía vencida, 2 h para cambios) y permisos (RLS). Las reglas se validan en el servidor con funciones `reservar`, `mover_turno`, `cancelar_turno`, etc.
- Pruebas de la base: `supabase/tests/run.sh` contra un Postgres local (usa `PGHOST`, `PGPORT`, `PGUSER`).
