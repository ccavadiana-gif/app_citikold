-- 41 · Alcances de TPG en Conciliación (viajes reclamados que TPG reconoce, rechaza o pasa de más)
-- Tabla nueva tpg_alcance + 2 funciones + 2 casos en api_core. No cambia tablas ni funciones existentes.
-- Estados: reconocido (TPG paga el reclamo), pagado (ya estaba dentro de una hora pagada completa),
--          rechazado (otro proveedor, no registra movimiento, etc.) y sobra (TPG lo pasa como nuestro y no está en la app).
-- Permiso: carga solo el administrador; lectura administrador y jefatura (solo consulta).
-- Idempotente. Por tocar api_core, aplicar en domingo. Rollback: 41-alcance-tpg-rollback.sql

create table if not exists tpg_alcance (
  id         bigserial primary key,
  semana     text not null,
  contenedor text not null,
  dia        text not null,
  placa      text not null default '',
  estado     text not null check (estado in ('reconocido','pagado','rechazado','sobra')),
  motivo     text not null default '',
  usd        numeric(10,2) not null default 0,
  hora       text not null default '',
  archivo    text not null default '',
  cargado    timestamptz not null default now()
);
create index if not exists tpg_alcance_semana on tpg_alcance (semana);
create index if not exists tpg_alcance_cont on tpg_alcance (contenedor, dia);
alter table tpg_alcance enable row level security;
revoke all on tpg_alcance from public, anon, authenticated;

-- Guarda un archivo de alcance: rows = [contenedor, día (aaaa-mm-dd), placa, estado, motivo, usd, hora]
-- Si se vuelve a subir el mismo archivo (mismo nombre) reemplaza lo anterior.
create or replace function f_alcance_guardar(a jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare u accesos := acceso(a ->> 0); arch text := left(trim(coalesce(a ->> 1, '')), 120); r jsonb := a -> 2; n int;
begin
  if u.rol <> 'admin' then perform e('Solo el administrador puede cargar los alcances de TPG.'); end if;
  if arch = '' then perform e('Falta el nombre del archivo.'); end if;
  if r is null or jsonb_typeof(r) <> 'array' or jsonb_array_length(r) = 0 then perform e('El archivo no trae viajes.'); end if;
  if jsonb_array_length(r) > 3000 then perform e('El archivo tiene demasiadas filas.'); end if;
  if exists (select 1 from jsonb_array_elements(r) x
              where coalesce(x ->> 1, '') !~ '^\d{4}-\d{2}-\d{2}$'
                 or coalesce(x ->> 3, '') not in ('reconocido', 'pagado', 'rechazado', 'sobra')
                 or length(norm(x ->> 0)) < 8) then
    perform e('El archivo tiene filas sin contenedor, sin fecha o con un estado no válido.');
  end if;
  delete from tpg_alcance where archivo = arch;
  insert into tpg_alcance (semana, contenedor, dia, placa, estado, motivo, usd, hora, archivo)
  select (date_trunc('week', (x ->> 1)::date))::date::text, norm(x ->> 0), x ->> 1, left(upper(trim(coalesce(x ->> 2, ''))), 12),
         x ->> 3, left(coalesce(x ->> 4, ''), 80), coalesce(nullif(x ->> 5, '')::numeric, 0), left(coalesce(x ->> 6, ''), 8), arch
    from jsonb_array_elements(r) x;
  get diagnostics n = row_count;
  perform audit('tpg_alcance', 'Cargó alcance de TPG «' || arch || '» (' || n || ' filas)');
  return jsonb_build_object('ok', true, 'filas', n);
end $$;

-- Lee los alcances de una semana (lunes aaaa-mm-dd). Por contenedor y día queda el último archivo cargado.
create or replace function f_alcance(a jsonb) returns jsonb language plpgsql stable set search_path to 'public', 'extensions' as $$
declare u accesos := acceso(a ->> 0); lu text := coalesce(a ->> 1, '');
begin
  if u.rol not in ('admin', 'jefatura') then perform e('Tu usuario no tiene permiso para esta pantalla.'); end if;
  if lu !~ '^\d{4}-\d{2}-\d{2}$' then perform e('Semana no válida.'); end if;
  return jsonb_build_object('rows', coalesce((
      select jsonb_agg(jsonb_build_array(q.contenedor, q.dia, q.placa, q.estado, q.motivo, q.usd, q.archivo) order by q.dia, q.contenedor)
        from (select distinct on (contenedor, dia, estado = 'sobra') contenedor, dia, placa, estado, motivo, usd, archivo
                from tpg_alcance where semana = lu order by contenedor, dia, estado = 'sobra', id desc) q), '[]'::jsonb),
    'archivos', coalesce((select jsonb_agg(z.archivo order by z.archivo) from (select distinct archivo from tpg_alcance where semana = lu) z), '[]'::jsonb));
end $$;

revoke all on function f_alcance_guardar(jsonb) from public, anon, authenticated;
revoke all on function f_alcance(jsonb) from public, anon, authenticated;

-- api_core: 2 casos nuevos. api_alcance es de solo lectura (sin bloqueo en fila); api_alcanceGuardar escribe y va con bloqueo.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
        lista text := E'''api_diasChofer'',''api_logError''';
        m text := E'  when ''api_login'', ''api_driverState'' then';
begin
  if d like '%api_alcance%' then return; end if;
  if (length(d) - length(replace(d, lista, ''))) <> length(lista) then raise exception 'lista de funciones de solo lectura no encontrada o repetida'; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador api_login no único'; end if;
  d := replace(d, lista, E'''api_diasChofer'',''api_alcance'',''api_logError''');
  d := replace(d, m, E'  when ''api_alcance'' then return f_alcance(a);\n  when ''api_alcanceGuardar'' then return f_alcance_guardar(a);\n' || m);
  execute d;
end $$;

-- Rollback: 41-alcance-tpg-rollback.sql
