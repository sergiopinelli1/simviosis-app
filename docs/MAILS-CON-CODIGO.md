# Mails con código (confirmar cuenta y cambiar contraseña)

La app ya tiene el lugar para escribir el código de 6 números. Falta que el mail lo traiga.
En el plan gratis de Supabase la plantilla del mail no se puede cambiar si no conectás
un servicio de mails propio. Usamos **Resend** (tiene plan gratis).

## 1. Resend
1. Creá una cuenta en https://resend.com.
2. **Domains → Add domain** → `simviosis.com`. Resend te muestra unos registros DNS: copialos en
   donde tenés el dominio (donde se compró simviosis.com). Esperá a que diga **Verified**.
3. **API Keys → Create API key** (permiso "Sending access"). Copiala.

## 2. Supabase
En el panel de Supabase, proyecto **simviosis** → **Authentication → Emails → SMTP Settings** → activar **Custom SMTP**:
- Sender email: `contacto@simviosis.com` (o `no-responder@simviosis.com`)
- Sender name: `Simviosis`
- Host: `smtp.resend.com` · Port: `465`
- Username: `resend` · Password: la API key de Resend

Guía oficial: https://resend.com/docs/send-with-supabase-smtp

## 3. Plantillas
En **Authentication → Emails → Templates**:

**Confirm sign up** — Asunto: `Tu código de Simviosis` — Texto:
```
<h2>Bienvenido a Simviosis</h2>
<p>Tu código para confirmar la cuenta es:</p>
<p style="font-size:28px;font-weight:bold;letter-spacing:4px">{{ .Token }}</p>
<p>Escribilo en la app. Si no fuiste vos, ignorá este mail.</p>
```

**Reset password** — Asunto: `Tu código para cambiar la contraseña` — Texto:
```
<p>Tu código para elegir una contraseña nueva es:</p>
<p style="font-size:28px;font-weight:bold;letter-spacing:4px">{{ .Token }}</p>
<p>Escribilo en la app. Si no lo pediste, ignorá este mail.</p>
```

## 4. Confirmar mail al crear cuenta (opcional)
Si querés que cada cliente nuevo confirme su mail con el código: **Authentication → Sign In / Providers → Email → Confirm email** encendido.
Si lo dejás apagado, entran directo con mail y contraseña (el código igual se usa para "Me olvidé la contraseña").
