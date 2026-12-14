-- 36 · Clientes y tarifas (etapa 2 del TMS). Solo administrador.
-- - Tabla `clientes`: datos básicos y activo/inactivo. `nombre` es el MISMO texto que ya guardan los viajes
--   en viajes.operacion (TPG, NAPORTEC, CONTECOM, DP WORLD), por eso NO se cambia nada en viajes ni en la conciliación.
-- - Tabla `tarifas`: por cliente, tipo de servicio/ruta, unidad de cobro, valor (USD) y vigencia (desde/hasta).
-- - Migración: se crean los clientes de config.clientes y los que ya aparezcan en viajes.operacion (sin perder datos).
-- - config.clientes (la lista que usa la pantalla de asignar viaje) se mantiene sincronizada con los clientes ACTIVOS.
-- - Funciones f_clientes_listar / f_cliente_guardar / f_tarifa_guardar / f_tarifa_eliminar + 4 casos en api_core
--   (api_clientes, api_clienteGuardar, api_tarifaGuardar, api_tarifaEliminar), todos exigen administrador.
-- Repetible: se puede ejecutar de nuevo sin duplicar. Rollback: 36-clientes-tarifas-rollback.sql

create table if not exists clientes (
  id           bigint generated always as identity primary key,
  nombre       text not null,                      -- igual a viajes.operacion; no se renombra
  razon_social text not null default '',
  ruc          text not null default '',
  contacto     text not null default '',
  correo       text not null default '',
  telefono     text not null default '',
  direccion    text not null default '',
  nota         text not null default '',
  activo       boolean not null default true,
  creado       timestamptz not null default now()
);
create unique index if not exists clientes_nombre_uq on clientes (upper(nombre));

create table if not exists tarifas (
  id            bigint generated always as identity primary key,
  cliente_id    bigint not null references clientes (id),
  servicio      text not null,                     -- tipo de servicio o ruta, p. ej. 'Cabotaje muelle-patio'
  origen        text not null default '',
  destino       text not null default '',
  unidad_cobro  text not null default 'Viaje',     -- Viaje, Hora, Día, Contenedor, Mes, Otro
  valor         numeric(12,2) not null check (valor > 0),
  moneda        text not null default 'USD',
  vigente_desde date not null,
  vigente_hasta date,                              -- vacío = sin fecha de fin
  nota          text not null default '',
  activo        boolean not null default true,
  creado        timestamptz not null default now(),
  check (vigente_hasta is null or vigente_hasta >= vigente_desde)
);
create index if not exists tarifas_cliente on tarifas (cliente_id, vigente_desde);

alter table clientes enable row level security;
alter table tarifas enable row level security;
revoke all on clientes, tarifas from public, anon, authenticated;

-- Migración: lo que ya existe como texto pasa a la tabla (no duplica si se repite)
insert into clientes (nombre)
select n from (
  select upper(btrim(x)) as n, k as o from jsonb_array_elements_text(coalesce((select datos -> 'clientes' from config where id = 1), '[]'::jsonb)) with ordinality as t(x, k)
  union all
  select upper(btrim(operacion)), 1000 from viajes where btrim(operacion) <> ''
) s
where n <> ''
group by n
order by min(o), n
on conflict do nothing;

-- Mantiene config.clientes = clientes activos (la pantalla de asignar viajes lee esa lista)
create or replace function f_clientes_sync() returns void language sql as $$
  update config set datos = jsonb_set(datos, '{clientes}',
    coalesce((select jsonb_agg(nombre order by id) from clientes where activo), '[]'::jsonb)) where id = 1
$$;
select f_clientes_sync();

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

create or replace function f_tarifa_guardar(a jsonb) returns jsonb language plpgsql as $$
declare
  id_ bigint := nullif(a ->> 'id', '')::bigint; c clientes;
  serv text := btrim(coalesce(a ->> 'servicio', '')); org text := btrim(coalesce(a ->> 'origen', '')); des text := btrim(coalesce(a ->> 'destino', ''));
  uni text := coalesce(nullif(btrim(a ->> 'unidad_cobro'), ''), 'Viaje'); val numeric; d1 date; d2 date;
  act boolean := coalesce((a ->> 'activo')::boolean, true); otra tarifas;
begin
  select * into c from clientes where id = nullif(a ->> 'cliente_id', '')::bigint;
  if c.id is null then perform e('Elige el cliente.'); end if;
  if length(serv) < 2 or length(serv) > 100 then perform e('Escribe el tipo de servicio o la ruta (2 a 100 letras).'); end if;
  if uni not in ('Viaje','Hora','Día','Contenedor','Mes','Otro') then perform e('Elige la unidad de cobro.'); end if;
  begin val := round((a ->> 'valor')::numeric, 2); exception when others then val := null; end;
  if val is null or val <= 0 or val > 9999999 then perform e('Escribe el valor en dólares (mayor que 0).'); end if;
  begin d1 := (a ->> 'desde')::date; exception when others then d1 := null; end;
  if d1 is null then perform e('Escribe desde qué fecha rige la tarifa.'); end if;
  begin d2 := nullif(a ->> 'hasta', '')::date; exception when others then perform e('La fecha final no es válida.'); end;
  if d2 is not null and d2 < d1 then perform e('La fecha final no puede ser anterior a la inicial.'); end if;
  if id_ is not null and not exists (select 1 from tarifas where id = id_) then perform e('La tarifa ya no existe. Actualiza la pantalla.'); end if;
  if act then                                       -- misma ruta y servicio: las vigencias no se pueden cruzar
    select * into otra from tarifas t
     where t.cliente_id = c.id and t.activo and t.id is distinct from id_ and lower(t.servicio) = lower(serv)
       and lower(t.origen) = lower(org) and lower(t.destino) = lower(des)
       and daterange(t.vigente_desde, t.vigente_hasta, '[]') && daterange(d1, d2, '[]') limit 1;
    if otra.id is not null then
      perform e('Ya hay una tarifa de ese servicio y ruta que cruza esas fechas (desde ' || to_char(otra.vigente_desde, 'DD/MM/YYYY')
        || coalesce(' hasta ' || to_char(otra.vigente_hasta, 'DD/MM/YYYY'), ' sin fecha final') || '). Ponle fecha final a la anterior.');
    end if;
  end if;
  if id_ is null then
    insert into tarifas (cliente_id, servicio, origen, destino, unidad_cobro, valor, vigente_desde, vigente_hasta, nota, activo)
    values (c.id, serv, org, des, uni, val, d1, d2, left(btrim(coalesce(a ->> 'nota', '')), 300), act);
    perform audit('clientes', 'nueva tarifa · ' || c.nombre || ' · ' || serv || ' · ' || val);
  else
    update tarifas set cliente_id = c.id, servicio = serv, origen = org, destino = des, unidad_cobro = uni, valor = val,
      vigente_desde = d1, vigente_hasta = d2, nota = left(btrim(coalesce(a ->> 'nota', '')), 300), activo = act where id = id_;
    perform audit('clientes', 'tarifa editada · ' || c.nombre || ' · ' || serv || ' · ' || val);
  end if;
  return f_clientes_listar();
end $$;

create or replace function f_tarifa_eliminar(a jsonb) returns jsonb language plpgsql as $$
declare t tarifas; c text;
begin
  select * into t from tarifas where id = nullif(a ->> 'id', '')::bigint;
  if t.id is null then perform e('La tarifa ya no existe. Actualiza la pantalla.'); end if;
  select nombre into c from clientes where id = t.cliente_id;
  delete from tarifas where id = t.id;
  perform audit('clientes', 'tarifa eliminada · ' || c || ' · ' || t.servicio || ' · ' || t.valor);
  return f_clientes_listar();
end $$;

-- Para la etapa de facturación: tarifa que rige en una fecha para un cliente y servicio
create or replace function f_tarifa_vigente(p_cliente text, p_servicio text, p_fecha date default current_date)
returns tarifas language sql stable as $$
  select t.* from tarifas t join clientes c on c.id = t.cliente_id
   where upper(c.nombre) = upper(btrim(p_cliente)) and lower(t.servicio) = lower(btrim(p_servicio)) and t.activo
     and t.vigente_desde <= p_fecha and (t.vigente_hasta is null or t.vigente_hasta >= p_fecha)
   order by t.vigente_desde desc limit 1
$$;

revoke all on function f_clientes_sync() from public, anon, authenticated;
revoke all on function f_clientes_listar() from public, anon, authenticated;
revoke all on function f_cliente_guardar(jsonb) from public, anon, authenticated;
revoke all on function f_tarifa_guardar(jsonb) from public, anon, authenticated;
revoke all on function f_tarifa_eliminar(jsonb) from public, anon, authenticated;
revoke all on function f_tarifa_vigente(text, text, date) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m text := E'  when ''api_logError'' then';
begin
  if d like '%api_clienteGuardar%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador no único'; end if;
  d := replace(d, m, E'  when ''api_clientes'' then perform auth(a ->> 0); return f_clientes_listar();\n'
    || E'  when ''api_clienteGuardar'' then perform auth(a ->> 0); return f_cliente_guardar(coalesce(a -> 1, ''{}''));\n'
    || E'  when ''api_tarifaGuardar'' then perform auth(a ->> 0); return f_tarifa_guardar(coalesce(a -> 1, ''{}''));\n'
    || E'  when ''api_tarifaEliminar'' then perform auth(a ->> 0); return f_tarifa_eliminar(coalesce(a -> 1, ''{}''));\n' || m);
  execute d;
end $$;
