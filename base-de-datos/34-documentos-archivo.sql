-- 34 · Archivo (PDF) de cada documento. Requiere haber ejecutado antes 33-documentos.sql.
-- La app convierte la foto del documento a PDF en el navegador (o acepta un PDF) y lo guarda en la base de datos,
-- en una tabla aparte (documentos_archivos), para que quede el registro. Un archivo por documento; al subir otro, reemplaza al anterior.
-- Se guarda en la base y no en Storage porque toda la app entra con PIN por la función api() (no hay sesión de Supabase Auth).
-- - api_documentoArchivoGuardar (solo administrador): sube o reemplaza el PDF (máx. 3 MB, debe ser PDF de verdad).
-- - api_documentoArchivo (administrador y despacho): descarga el PDF para verlo.
-- - api_documentoArchivoBorrar (solo administrador): quita el archivo y deja el documento.
-- Al quitar un documento se borra también su archivo. El enlace (Drive) sigue disponible como alternativa.
-- Idempotente. Deshacer: 34-documentos-archivo-rollback.sql.

create table if not exists documentos_archivos (
  doc_id  text primary key references documentos (id) on delete cascade,
  nombre  text not null default 'documento.pdf',
  tam     integer not null,
  datos   bytea not null,
  subido  timestamptz not null default now(),
  por     text not null default ''
);
alter table documentos_archivos enable row level security;
revoke all on documentos_archivos from anon, authenticated;

create or replace function f_documentos_listar() returns jsonb language sql stable as $$
  select jsonb_build_object(
    'hoy', to_char((now() at time zone 'America/Guayaquil')::date, 'YYYY-MM-DD'),
    'tipos', jsonb_build_object('placa', to_jsonb(f_documentos_tipos('placa')), 'chofer', to_jsonb(f_documentos_tipos('chofer'))),
    'docs', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', d.id, 'ent', d.ent, 'ent_id', d.ent_id, 'nombre', x.nombre, 'proyecto', x.proyecto, 'activo', x.activo,
          'tipo', d.tipo, 'numero', d.numero, 'emision', to_char(d.emision, 'YYYY-MM-DD'), 'vence', to_char(d.vence, 'YYYY-MM-DD'),
          'enlace', d.enlace, 'nota', d.nota,
          'archivo', a.doc_id is not null, 'archivo_tam', a.tam, 'archivo_nombre', a.nombre) order by d.vence, x.nombre)
      from documentos d
      join (select 'placa' as ent, id, trim(placa) as nombre, proyecto, habilitada as activo from placas
            union all
            select 'chofer', id, trim(nombre), proyecto, habilitada from choferes) x on x.ent = d.ent and x.id = d.ent_id
      left join (select doc_id, tam, nombre from documentos_archivos) a on a.doc_id = d.id), '[]'::jsonb),
    'placas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', trim(placa), 'proyecto', proyecto, 'activo', habilitada) order by trim(placa)) from placas), '[]'::jsonb),
    'choferes', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', trim(nombre), 'proyecto', proyecto, 'activo', habilitada) order by trim(nombre)) from choferes), '[]'::jsonb))
$$;
revoke all on function f_documentos_listar() from public, anon, authenticated;

create or replace function f_documento_archivo_guardar(p_id text, p_nombre text, p_b64 text) returns jsonb language plpgsql as $$
declare d documentos; bin bytea; nom text; nm text := left(regexp_replace(btrim(coalesce(p_nombre, '')), '[^A-Za-z0-9._ -]', '_', 'g'), 80);
begin
  select * into d from documentos where id = p_id;
  if d.id is null then perform e('El documento ya no existe. Actualiza la pantalla.'); end if;
  if coalesce(p_b64, '') = '' or length(p_b64) > 4300000 then perform e('El archivo es demasiado grande (máximo 3 MB). Toma la foto con menos resolución.'); end if;
  begin bin := decode(p_b64, 'base64'); exception when others then perform e('El archivo no se pudo leer. Intenta de nuevo.'); end;
  if octet_length(bin) > 3145728 then perform e('El archivo es demasiado grande (máximo 3 MB).'); end if;
  if encode(substring(bin from 1 for 5), 'escape') <> '%PDF-' then perform e('El archivo no es un PDF válido.'); end if;
  if nm = '' then nm := 'documento.pdf'; end if;
  if lower(nm) !~ '\.pdf$' then nm := nm || '.pdf'; end if;
  insert into documentos_archivos (doc_id, nombre, tam, datos, por) values (p_id, nm, octet_length(bin), bin, actor())
  on conflict (doc_id) do update set nombre = excluded.nombre, tam = excluded.tam, datos = excluded.datos, subido = now(), por = excluded.por;
  if d.ent = 'placa' then select trim(placa) into nom from placas where id = d.ent_id; else select trim(nombre) into nom from choferes where id = d.ent_id; end if;
  perform audit('documentos', 'archivo PDF · ' || coalesce(nom, d.ent_id) || ' · ' || d.tipo || ' · ' || (octet_length(bin) / 1024) || ' KB');
  return f_documentos_listar();
end $$;

create or replace function f_documento_archivo_leer(p_id text) returns jsonb language plpgsql stable as $$
declare a documentos_archivos;
begin
  select * into a from documentos_archivos where doc_id = p_id;
  if a.doc_id is null then perform e('Este documento no tiene archivo.'); end if;
  return jsonb_build_object('nombre', a.nombre, 'b64', encode(a.datos, 'base64'));
end $$;

create or replace function f_documento_archivo_borrar(p_id text) returns jsonb language plpgsql as $$
begin
  delete from documentos_archivos where doc_id = p_id;
  perform audit('documentos', 'archivo PDF quitado · documento ' || p_id);
  return f_documentos_listar();
end $$;

revoke all on function f_documento_archivo_guardar(text, text, text) from public, anon, authenticated;
revoke all on function f_documento_archivo_leer(text) from public, anon, authenticated;
revoke all on function f_documento_archivo_borrar(text) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m text := E'  when ''api_logError'' then';
begin
  if d like '%api_documentoArchivoGuardar%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador no único'; end if;
  d := replace(d, m, E'  when ''api_documentoArchivoGuardar'' then perform auth(a ->> 0); return f_documento_archivo_guardar(a ->> 1, a ->> 2, a ->> 3);\n'
    || E'  when ''api_documentoArchivo'' then perform auth(a ->> 0, ''documentos''); return f_documento_archivo_leer(a ->> 1);\n'
    || E'  when ''api_documentoArchivoBorrar'' then perform auth(a ->> 0); return f_documento_archivo_borrar(a ->> 1);\n' || m);
  execute d;
end $$;
