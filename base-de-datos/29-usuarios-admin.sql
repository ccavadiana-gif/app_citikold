-- 29 · Usuarios del sistema (solo administrador): ver y administrar los accesos de despacho, gerencia, jefatura,
-- mantenimiento, puente y visor; crear usuarios, cambiar su perfil (rol) y PIN, activar o desactivar.
-- Funciones nuevas f_usuarios_listar / f_usuario_guardar + 2 casos en api_core (api_usuarios, api_usuarioGuardar),
-- ambos exigen administrador (auth sin permiso). No toca la pantalla del chofer. Idempotente.
create or replace function f_usuarios_listar() returns jsonb language sql stable as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'nombre', nombre, 'pin', pin, 'rol', rol, 'activo', activo)
         order by case rol when 'admin' then 0 when 'despacho' then 1 when 'gerencia' then 2 when 'jefatura' then 3 else 4 end, nombre), '[]'::jsonb)
  from accesos
$$;

create or replace function f_usuario_guardar(a jsonb) returns jsonb language plpgsql as $$
declare
  o accesos; id_ text := nullif(a ->> 'id', ''); nom text := btrim(coalesce(a ->> 'nombre', ''));
  rol_ text := coalesce(a ->> 'rol', ''); pin_ text := btrim(coalesce(a ->> 'pin', ''));
  act boolean := coalesce((a ->> 'activo')::boolean, true);
begin
  if length(nom) < 2 or length(nom) > 60 then perform e('Escribe el nombre del usuario (2 a 60 letras).'); end if;
  if id_ is not null then
    select * into o from accesos where id = id_;
    if o.id is null then perform e('El usuario ya no existe. Actualiza la pantalla.'); end if;
  end if;
  if o.id is not null and o.rol = 'admin' then
    rol_ := 'admin'; act := true;                                   -- el administrador no puede perder su perfil ni desactivarse
  elsif rol_ not in ('despacho','gerencia','jefatura','mantenimiento','puente','visor') then
    perform e('Elige un perfil válido.');
  end if;
  if o.id is null or pin_ <> '' then
    if pin_ !~ '^[A-Za-z0-9]{4,12}$' then perform e('El PIN debe tener de 4 a 12 letras o números (sin espacios ni símbolos).'); end if;
  else
    pin_ := o.pin;                                                  -- sin cambiar el PIN
  end if;
  if act and exists (select 1 from accesos where activo and pin = pin_ and id is distinct from id_) then
    perform e('Ese PIN ya lo usa otro usuario activo. Elige otro.');
  end if;
  if id_ is null then
    insert into accesos (nombre, pin, rol, activo) values (nom, pin_, rol_, act);
    perform audit('usuarios', 'nuevo ' || rol_ || ' · ' || nom);
  else
    update accesos set nombre = nom, pin = pin_, rol = rol_, activo = act where id = id_;
    perform audit('usuarios', 'editado ' || rol_ || ' · ' || nom || case when pin_ <> o.pin then ' · PIN cambiado' else '' end
      || case when act <> o.activo then (case when act then ' · activado' else ' · desactivado' end) else '' end
      || case when rol_ <> o.rol then ' · perfil ' || o.rol || ' → ' || rol_ else '' end);
  end if;
  return f_usuarios_listar();
end $$;

revoke all on function f_usuarios_listar() from public, anon, authenticated;
revoke all on function f_usuario_guardar(jsonb) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m text := E'  when ''api_logError'' then';
begin
  if d like '%api_usuarioGuardar%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador no único'; end if;
  d := replace(d, m, E'  when ''api_usuarios'' then perform auth(a ->> 0); return f_usuarios_listar();\n'
    || E'  when ''api_usuarioGuardar'' then perform auth(a ->> 0); return f_usuario_guardar(coalesce(a -> 1, ''{}''));\n' || m);
  execute d;
end $$;
