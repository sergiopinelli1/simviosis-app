# Mails con código (confirmar cuenta y cambiar contraseña)

La app ya está lista: muestra una casilla para escribir el código de 6 números y, mientras el mail
siga trayendo un link, también funciona tocando el link. Para que el mail traiga el código hay que
conectar Resend a Supabase (en el plan gratis de Supabase la plantilla del mail solo se puede
cambiar con un servicio de mails propio). Se hace una sola vez, unos 20 minutos.

**Costo:** Resend tiene plan gratis (alrededor de 3.000 mails por mes y 100 por día), sin tarjeta.
**Seguridad:** la clave de Resend queda guardada solo en Supabase; la app nunca la ve.

## 1. Cuenta en Resend
1. Entrá a https://resend.com → **Sign up** (podés usar Google).
2. **Domains → Add domain** → escribí `simviosis.com` → región la que viene por defecto.
3. Resend te muestra 3 o 4 registros DNS (tipo TXT y MX). Entrá donde compraste el dominio
   simviosis.com (por ejemplo NIC Argentina, GoDaddy, Hostinger, Wix) → DNS → agregá cada
   registro tal cual (nombre y valor). Volvé a Resend y tocá **Verify**. Puede tardar de unos
   minutos a unas horas: tiene que quedar en **Verified**.
4. **API Keys → Create API key** → nombre `supabase`, permiso **Sending access** → **Add**.
   Copiá la clave (empieza con `re_`). Se muestra una sola vez.

## 2. Conectar Resend en Supabase
Panel de Supabase → proyecto **simviosis** → **Authentication → Emails → SMTP Settings** →
encendé **Enable Custom SMTP** y completá:
- Sender email: `no-responder@simviosis.com`
- Sender name: `Simviosis`
- Host: `smtp.resend.com`
- Port: `465`
- Username: `resend`
- Password: la clave de Resend (la que empieza con `re_`)

Guardá. Guía oficial: https://resend.com/docs/send-with-supabase-smtp

## 3. Plantillas con el código
En **Authentication → Emails → Templates** cambiá estas dos (borrá el texto que tienen y pegá esto):

**Confirm sign up** — Asunto: `Tu código de Simviosis`
```
<h2>Bienvenido a Simviosis</h2>
<p>Tu código para confirmar la cuenta es:</p>
<p style="font-size:28px;font-weight:bold;letter-spacing:4px">{{ .Token }}</p>
<p>Escribilo en la app. Si no fuiste vos, ignorá este mail.</p>
```

**Reset password** — Asunto: `Tu código para cambiar la contraseña`
```
<p>Tu código para elegir una contraseña nueva es:</p>
<p style="font-size:28px;font-weight:bold;letter-spacing:4px">{{ .Token }}</p>
<p>Escribilo en la app. Si no lo pediste, ignorá este mail.</p>
```

## 4. Confirmar mail al crear cuenta (opcional)
Si querés que cada cliente nuevo confirme su mail con el código:
**Authentication → Sign In / Providers → Email → Confirm email** encendido.
Si lo dejás apagado, entran directo con mail y contraseña (el código igual se usa para
"Me olvidé la contraseña").

## 5. Probar
Desde la app: **Entrar con mail → Me olvidé la contraseña** con tu mail. Tiene que llegar un mail
de `no-responder@simviosis.com` con 6 números. Si llega, está todo listo.
