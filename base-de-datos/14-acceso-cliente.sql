-- =====================================================================
-- 14. Acceso de cliente (solo lectura): viajes del turno en curso
-- ---------------------------------------------------------------------
-- El cliente entra con correo y contraseña reales (Supabase Auth) en
-- https://ccavadiana-gif.github.io/app_citikold/cliente.html
-- Solo puede llamar a cliente_viajes(): no puede leer tablas ni usar api().
-- Usuario: en la pantalla se escribe solo el usuario (p. ej. SupervisorTPG); en Supabase Auth
-- es el correo usuario@clientes.citikold.com (en minúsculas). No se envía ningún correo.
--
-- Dar acceso a un cliente:
--   1) Authentication > Users > Add user > Create new user:
--      correo supervisortpg@clientes.citikold.com, la contraseña, y marcar «Auto Confirm User».
--   2) insert into clientes_acceso (correo, nombre, cliente)
--      values ('supervisortpg@clientes.citikold.com', 'Supervisor TPG', 'TPG')
--      on conflict (correo) do update set nombre = excluded.nombre, cliente = excluded.cliente, activo = true;
-- Quitar el acceso: update clientes_acceso set activo = false where correo = 'supervisortpg@clientes.citikold.com';
-- Se puede ejecutar más de una vez.
-- =====================================================================

-- Quién es cliente y qué cliente ve (vacío = todos los clientes).
create table if not exists clientes_acceso (
  correo  text primary key check (correo = lower(trim(correo))),
  nombre  text not null default '',
  cliente text not null default '',          -- p. ej. 'TPG': filtra viajes.operacion
  activo  boolean not null default true,
  creado  timestamptz not null default now()
);
alter table clientes_acceso enable row level security;   -- sin políticas: nadie la lee desde el navegador
revoke all on table clientes_acceso from public, anon, authenticated;

-- Viajes del turno en curso, solo de lectura y solo para un cliente dado de alta y activo.
create or replace function cliente_viajes() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare c clientes_acceso; h int := hora_ec(now()); med timestamptz := (dia_ec(now())::text || ' 00:00:00-05')::timestamptz;
        ini timestamptz; fin timestamptz; tn text := turno_de(now());
begin
  select ca.* into c from clientes_acceso ca join auth.users u on lower(u.email) = ca.correo
   where u.id = auth.uid() and ca.activo;
  if c.correo is null then
    raise exception using message = 'Tu usuario no tiene acceso a esta pantalla. Escribe a Citikold.', errcode = '42501';
  end if;
  ini := case when h >= 7 and h < 19 then med + interval '7 hours' when h >= 19 then med + interval '19 hours' else med - interval '5 hours' end;
  fin := ini + interval '12 hours';
  return jsonb_build_object('now', ms(now()), 'ini', ms(ini), 'turno', tn, 'nombre', c.nombre, 'cliente', c.cliente,
    'viajes', (select coalesce(jsonb_agg(jsonb_build_object('chofer', v.chofer, 'viaje_no', v.viaje_no, 'placa', v.placa,
                 'contenedor', v.contenedor, 'medida', v.medida, 'origen', v.origen, 'destino', v.destino,
                 'paso', v.paso, 'estado', v.estado, 'creado', ms(v.creado),
                 't1', ms(v.t1), 't2', ms(v.t2), 't3', ms(v.t3), 't4', ms(v.t4), 't5', ms(v.t5), 't6', ms(v.t6)) order by v.creado), '[]')
               from viajes v
              where v.turno = tn and v.creado > ini - interval '1 day'
                and (c.cliente = '' or v.operacion = c.cliente)
                and ((v.estado = 'activo')
                  or (v.estado = 'finalizado' and v.t6 >= ini and v.t6 < fin))));
end $$;
revoke all on function cliente_viajes() from public, anon, authenticated;
grant execute on function cliente_viajes() to authenticated;
