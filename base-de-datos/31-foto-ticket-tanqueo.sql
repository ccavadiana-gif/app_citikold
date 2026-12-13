-- 31 · Foto del ticket de tanqueo (requiere la 25: tabla tanqueos)
-- El chofer ingresa galones y costo y fotografía el ticket del surtidor. La foto es opcional: si no puede, el tanqueo
-- queda "sin foto" y la sube después (cámara o galería). La foto se guarda en tanqueo_fotos (JPG/WebP ya comprimido, ~100 KB).
-- Datos compartidos que toca (avisar para actualizar el contexto común): tanqueos.foto, tabla tanqueo_fotos,
-- api_tanqueoFoto, api_tanqueosPend, api_tanqueosLista, api_tanqueoFotoVer.
alter table tanqueos add column if not exists foto boolean not null default false;

create table if not exists tanqueo_fotos (
  tanqueo_id text primary key references tanqueos(id) on delete cascade,
  creado     timestamptz not null default now(),
  tipo       text not null default 'image/jpeg',
  datos      text not null
);
alter table tanqueo_fotos enable row level security;
revoke all on tanqueo_fotos from anon, authenticated;

-- Chofer: sube la foto de un tanqueo suyo. a = [chofer, pin, id del tanqueo, foto como data URL]
create or replace function f_tanqueo_foto(a jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare c choferes := chk(a ->> 0, a ->> 1); t tanqueos; d text := coalesce(a ->> 3, ''); m text; b text;
begin
  select * into t from tanqueos where id = coalesce(a ->> 2, '') and chofer_id = c.id;
  if t.id is null then perform e('No encontré ese tanqueo.'); end if;
  if t.creado < now() - interval '7 days' then perform e('Ese tanqueo es muy antiguo para agregarle la foto. Avisa a despacho.'); end if;
  m := substring(d from '^data:(image/(?:jpeg|webp));base64,');
  if m is null then perform e('La foto debe ser JPG o WebP.'); end if;
  b := substring(d from position(',' in d) + 1);
  if length(b) < 2000 then perform e('La foto está vacía. Toma otra.'); end if;
  if length(b) > 600000 then perform e('La foto es muy pesada. Toma otra.'); end if;
  if b !~ '^[A-Za-z0-9+/=]+$' then perform e('La foto no es válida.'); end if;
  insert into tanqueo_fotos (tanqueo_id, tipo, datos) values (t.id, m, b)
  on conflict (tanqueo_id) do update set tipo = excluded.tipo, datos = excluded.datos, creado = now();
  update tanqueos set foto = true where id = t.id;
  perform audit('tanqueoFoto', t.placa || ' · ' || trim(c.nombre) || ' · foto del ticket');
  return jsonb_build_object('ok', true);
end $$;

-- Chofer: sus tanqueos de los últimos 7 días que aún no tienen foto. a = [chofer, pin]
create or replace function f_tanqueos_pend(a jsonb) returns jsonb language plpgsql stable set search_path to 'public', 'extensions' as $$
declare c choferes := chk(a ->> 0, a ->> 1);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 't', ms(x.creado), 'gal', x.galones, 'costo', x.costo, 'placa', x.placa) order by x.creado desc)
                     from tanqueos x where x.chofer_id = c.id and not x.foto and x.creado > now() - interval '7 days'), '[]'::jsonb);
end $$;

-- Despacho, asistentes, Jefatura y administrador: tanqueos de un turno. a = [pin, fecha (aaaa-mm-dd), turno]
create or replace function f_tanqueos_lista(a jsonb) returns jsonb language plpgsql stable set search_path to 'public', 'extensions' as $$
declare u accesos := auth(a ->> 0, 'estadisticas'); f date := (a ->> 1)::date; tn text := coalesce(a ->> 2, '');
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 't', ms(x.creado), 'chofer', x.chofer, 'placa', x.placa, 'proyecto', x.proyecto,
                     'gal', x.galones, 'costo', x.costo, 'lleno', x.lleno, 'foto', x.foto) order by x.creado)
                     from tanqueos x
                    where (tn = '' or x.turno = tn)
                      and ((x.creado at time zone 'America/Guayaquil') - case when x.turno = 'Nocturno' and extract(hour from x.creado at time zone 'America/Guayaquil') < 12 then interval '1 day' else interval '0' end)::date = f), '[]'::jsonb);
end $$;

-- Misma audiencia: devuelve la foto de un tanqueo (data URL) o null si no hay. a = [pin, id del tanqueo]
create or replace function f_tanqueo_foto_ver(a jsonb) returns jsonb language plpgsql stable set search_path to 'public', 'extensions' as $$
declare u accesos := auth(a ->> 0, 'estadisticas'); f tanqueo_fotos;
begin
  select * into f from tanqueo_fotos where tanqueo_id = coalesce(a ->> 1, '');
  if f.tanqueo_id is null then return jsonb_build_object('foto', null); end if;
  return jsonb_build_object('foto', 'data:' || f.tipo || ';base64,' || f.datos);
end $$;

-- Retención (no se programa sola): borra las fotos de más de N días y deja el tanqueo con sus números
create or replace function f_tanqueo_fotos_purgar(dias int default 180) returns int language plpgsql set search_path to 'public', 'extensions' as $$
declare n int;
begin
  delete from tanqueo_fotos where creado < now() - make_interval(days => dias);
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function f_tanqueo_fotos_purgar(int) from anon, authenticated, public;

-- api_core: 4 casos nuevos
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m text := E'  when ''api_logError'' then';
begin
  if d like '%api_tanqueoFoto%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador no único'; end if;
  d := replace(d, m, E'  when ''api_tanqueoFoto'' then return f_tanqueo_foto(a);\n'
    || E'  when ''api_tanqueosPend'' then return f_tanqueos_pend(a);\n'
    || E'  when ''api_tanqueosLista'' then return f_tanqueos_lista(a);\n'
    || E'  when ''api_tanqueoFotoVer'' then return f_tanqueo_foto_ver(a);\n' || m);
  execute d;
end $$;
