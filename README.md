# Turnos online para barberías

Demo de reserva de turnos estilo AgendaPro, multi-barbería, conectada a Supabase.

- **Cliente:** elige servicio → barbero → día y hora → deja nombre y celular → confirma.
- **Panel del dueño** (`#panel`, con PIN): agenda del día, confirmar/atender/cancelar, WhatsApp al cliente, clientes y ajustes (nombre, color, horarios, barberos, servicios y precios). Se actualiza solo cada pocos segundos.
- **Mis demos** (`#admin`, con clave de administrador): crear una barbería nueva y copiar su link.

## Links

- Barbería de prueba: `https://TU-SITIO.vercel.app/?b=demo` (PIN 1234)
- Otra barbería: `https://TU-SITIO.vercel.app/?b=nombre-de-la-barberia`
- Panel: agregar `#panel` al final del link
- Crear demos: `https://TU-SITIO.vercel.app/#admin`

## Base de datos

`supabase-barberia.sql` crea las tablas `barb_*` y las funciones con PIN. Los datos solo se leen o cambian a través de esas funciones (RLS activado, sin acceso directo a las tablas).

---
Propiedad de Cordobes Fausto · [F-C Web Studio](https://f-cwebstudio.vercel.app/) · WhatsApp 2944 242906
