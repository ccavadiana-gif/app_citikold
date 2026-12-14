-- Rollback de 37: devuelve las funciones a la versión del 36 y quita forma de pago y plazo.
create or replace function f_clientes_listar() returns jsonb language sql stable as $$
  select jsonb_build_object(
    'clientes', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'nombre', c.nombre, 'razon_social', c.razon_social, 'ruc', c.ruc, 'contacto', c.contacto,
        'correo', c.correo, 'telefono', c.telefono, 'direccion', c.direccion, 'nota', c.nota, 'activo', c.activo,
        'viajes', (select count(*) from viajes v where upper(btrim(v.operacion)) = upper(c.nombre)),
        'tarifas', (select count(*) from tarifas t where t.cliente_id = c.id and t.activo
                      and t.vigente_desde <= current_date and (t.vigente_hasta is null or t.vigente_hasta >= current_date))
      ) order by c.activo desc, c.id) from clientes c), '[]'::jsonb),
    'tarifas', coalesce((select jsonb_agg(jsonb_build_object(
        'id', t.id, 'cliente_id', t.cliente_id, 'servicio', t.servicio, 'origen', t.origen, 'destino', t.destino,
        'unidad_cobro', t.unidad_cobro, 'valor', t.valor, 'moneda', t.moneda, 'desde', t.vigente_desde::text,
        'hasta', t.vigente_hasta::text, 'nota', t.nota, 'activo', t.activo)
        order by t.cliente_id, lower(t.servicio), t.vigente_desde desc) from tarifas t), '[]'::jsonb),
    'hoy', current_date::text)
$$;

create or replace function f_cliente_guardar(a jsonb) returns jsonb language plpgsql as $$
declare
  o clientes; id_ bigint := nullif(a ->> 'id', '')::bigint;
  nom text := upper(regexp_replace(btrim(coalesce(a ->> 'nombre', '')), '\s+', ' ', 'g'));
  act boolean := coalesce((a ->> 'activo')::boolean, true);
  correo_ text := btrim(coalesce(a ->> 'correo', ''));
begin
  if id_ is not null then
    select * into o from clientes where id = id_;
    if o.id is null then perform e('El cliente ya no existe. Actualiza la pantalla.'); end if;
    nom := o.nombre;                                  -- el nombre no cambia: es el que ya usan los viajes
  elsif length(nom) < 2 or length(nom) > 40 then
    perform e('Escribe el nombre del cliente (2 a 40 letras), igual a como se elige al asignar un viaje.');
  elsif exists (select 1 from clientes where upper(nombre) = nom) then
    perform e('Ese cliente ya existe.');
  end if;
  if correo_ <> '' and correo_ !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then perform e('El correo no parece válido.'); end if;
  if id_ is null then
    insert into clientes (nombre, razon_social, ruc, contacto, correo, telefono, direccion, nota, activo)
    values (nom, left(btrim(coalesce(a ->> 'razon_social', '')), 120), left(btrim(coalesce(a ->> 'ruc', '')), 20),
            left(btrim(coalesce(a ->> 'contacto', '')), 80), left(correo_, 120), left(btrim(coalesce(a ->> 'telefono', '')), 30),
            left(btrim(coalesce(a ->> 'direccion', '')), 160), left(btrim(coalesce(a ->> 'nota', '')), 300), act);
    perform audit('clientes', 'nuevo cliente · ' || nom);
  else
    update clientes set razon_social = left(btrim(coalesce(a ->> 'razon_social', '')), 120), ruc = left(btrim(coalesce(a ->> 'ruc', '')), 20),
      contacto = left(btrim(coalesce(a ->> 'contacto', '')), 80), correo = left(correo_, 120),
      telefono = left(btrim(coalesce(a ->> 'telefono', '')), 30), direccion = left(btrim(coalesce(a ->> 'direccion', '')), 160),
      nota = left(btrim(coalesce(a ->> 'nota', '')), 300), activo = act where id = id_;
    perform audit('clientes', 'editado ' || nom || case when act <> o.activo then (case when act then ' · activado' else ' · desactivado' end) else '' end);
  end if;
  perform f_clientes_sync();
  return f_clientes_listar();
end $$;

revoke all on function f_clientes_listar() from public, anon, authenticated;
revoke all on function f_cliente_guardar(jsonb) from public, anon, authenticated;
alter table clientes drop constraint if exists clientes_forma_pago_ck;
alter table clientes drop column if exists forma_pago;
alter table clientes drop column if exists plazo_dias;
