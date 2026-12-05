-- =====================================================================
-- 19 · Paso 2 de la auditoría (A1): bloqueo por chofer y por dispositivo + código de rescate
-- ---------------------------------------------------------------------
-- Antes: 5 intentos fallidos bloqueaban al chofer en todos los teléfonos, y 30 fallidos bloqueaban a TODO el despacho.
-- Ahora cada teléfono/computador tiene un identificador al azar (ya existía para despacho: «PIN~equipo»).
--   · Un dispositivo que ya entró bien una vez es «conocido». Sus intentos se cuentan solos (5 por 10 min):
--     nadie desde afuera puede dejarlo sin entrar.
--   · Los dispositivos nuevos comparten un solo contador por chofer (5 por 10 min) y, en despacho, un tope
--     de 30 por 10 min. Eso frena a quien pruebe PIN desde afuera sin afectar a los equipos conocidos.
--   · Cuando se llega a esos topes se anota una alerta en Auditoría (usuario «Sistema»).
--   · Código de rescate: si un dispositivo de despacho queda bloqueado, el código desbloquea y lo marca como conocido.
-- Compatible con la app actual: sin identificador de dispositivo todo funciona como hoy.
-- IMPORTANTE: ejecutar este SQL ANTES de unir el PR de la app (la app nueva envía el identificador).
-- Después de ejecutarlo, corre:  select rescate_nuevo();   y guarda el código que devuelve (se muestra una sola vez).
-- Se puede ejecutar más de una vez. Para deshacerlo: 19-paso2-rollback.sql
-- =====================================================================
begin;

-- 1. Tablas ---------------------------------------------------------------------
create table if not exists dispositivos (          -- dispositivos que ya entraron con un PIN correcto
  k       text primary key,                        -- 'c:<chofer>:<dispositivo>' o 'adm:<dispositivo>'
  creado  timestamptz not null default now(),
  ultimo  timestamptz not null default now()
);
create table if not exists rescate (               -- código de rescate de despacho (solo su huella cifrada)
  id      int primary key check (id = 1),
  hash    text not null,
  creado  timestamptz not null default now()
);
alter table dispositivos enable row level security;
alter table rescate enable row level security;
revoke all on table dispositivos, rescate from public, anon, authenticated;

-- 2. Utilidades --------------------------------------------------------------------
-- Separa «PIN~dispositivo» (el último ~ manda) y limpia el dispositivo: {pin, dispositivo}
create or replace function pin_parte(p_pin text) returns text[]
language plpgsql immutable set search_path = public, extensions as $$
declare q text := coalesce(p_pin, ''); i int; cod text; cid text;
begin
  i := length(q) - strpos(reverse(q), '~') + 1;
  if strpos(q, '~') > 0 then cod := left(q, i - 1); cid := substr(q, i + 1); else cod := q; cid := ''; end if;
  return array[cod, left(regexp_replace(cid, '[^A-Za-z0-9]', '', 'g'), 24)];
end $$;

create or replace function alerta_acceso(texto text) returns void
language sql set search_path = public, extensions as $$
  insert into auditoria (usuario, accion, detalle) values ('Sistema', 'alerta_acceso', left(texto, 300)) $$;

-- 3. Chofer ----------------------------------------------------------------------------
create or replace function chk(p_id text, p_pin text) returns choferes
language plpgsql set search_path = public, extensions as $$
declare c choferes; pc text[] := pin_parte(p_pin); cod text := pc[1]; cid text := pc[2];
        conocido boolean := false; kb text; kd text;
begin
  select * into c from choferes where id = p_id;
  if c.id is null or not c.habilitada then perform e('Chofer no encontrado.'); end if;
  kd := 'c:' || c.id || ':' || cid;
  if length(cid) >= 10 then conocido := exists (select 1 from dispositivos where k = kd); end if;
  kb := case when conocido then 'c' || c.id || '~' || cid else 'c' || c.id end;   -- contador propio o el compartido por dispositivos nuevos
  perform bloqueo(kb);
  if trim(c.pin) = '' then perform e('Tu PIN aún no está generado. Pídelo a despacho.'); end if;
  if solo_digitos(c.pin) = '' or solo_digitos(c.pin) <> solo_digitos(cod) then
    perform e_pin('Cédula o PIN incorrecto', kb);
  end if;
  delete from intentos where k = kb;
  if length(cid) >= 10 then
    if conocido then update dispositivos set ultimo = now() where k = kd and ultimo < now() - interval '1 day';
    else insert into dispositivos (k) values (kd) on conflict do nothing; end if;
  end if;
  return c;
end $$;

-- 4. Despacho ----------------------------------------------------------------------------
create or replace function acceso(p_pin text) returns accesos
language plpgsql set search_path = public, extensions as $$
declare pc text[] := pin_parte(p_pin); cod text := pc[1]; cid text := coalesce(nullif(pc[2], ''), 'x'); a accesos;
        conocido boolean := false; kd text := 'adm_' || coalesce(nullif(pc[2], ''), 'x'); kt text := 'adm:' || coalesce(nullif(pc[2], ''), 'x');
        msg text := 'Demasiados intentos fallidos. Espera ' || cfg_num('minBloqueo') || ' minutos o usa el código de rescate.';
begin
  if not exists (select 1 from accesos where activo) then
    perform e('Falta configurar el PIN de despacho (tabla accesos).');
  end if;
  if length(cid) >= 10 then conocido := exists (select 1 from dispositivos where k = kt); end if;
  if exists (select 1 from intentos where k = kd and hasta > now() and n >= cfg_num('maxIntentos')) then perform e(msg); end if;
  if not conocido and exists (select 1 from intentos where k = 'admG' and hasta > now() and n >= 30) then perform e(msg); end if;
  select * into a from accesos where activo and pin = cod
   order by case rol when 'admin' then 5 when 'despacho' then 4 when 'mantenimiento' then 3 when 'gerencia' then 2 else 1 end desc
   limit 1;
  if a.id is null then
    perform e_pin('PIN incorrecto', case when conocido then kd else kd || ';admG' end);   -- el tope general solo cuenta dispositivos nuevos
  end if;
  delete from intentos where k = kd;
  if length(cid) >= 10 then
    if conocido then update dispositivos set ultimo = now() where k = kt and ultimo < now() - interval '1 day';
    else insert into dispositivos (k) values (kt) on conflict do nothing; end if;
  end if;
  return a;
end $$;

-- 5. Código de rescate ---------------------------------------------------------------------
-- Lo usa despacho desde la pantalla de PIN. Cinco intentos fallidos bloquean solo el rescate.
create or replace function f_rescate(a jsonb) returns jsonb
language plpgsql set search_path = public, extensions as $$
declare pc text[] := pin_parte(a ->> 0); cod text := upper(regexp_replace(pc[1], '[^A-Za-z0-9]', '', 'g')); cid text := pc[2]; h text;
begin
  perform bloqueo('resc');
  select hash into h from rescate where id = 1;
  if h is null then perform e('Todavía no hay código de rescate. Pídelo al administrador.'); end if;
  if cod = '' or crypt(cod, h) <> h then perform e_pin('Código de rescate incorrecto', 'resc'); end if;
  delete from intentos where k in ('resc', 'admG', 'adm_' || coalesce(nullif(cid, ''), 'x'));
  if length(cid) >= 10 then insert into dispositivos (k) values ('adm:' || cid) on conflict do nothing; end if;
  perform alerta_acceso('Se usó el código de rescate de despacho');
  return to_jsonb(true);
end $$;

-- Crea (o cambia) el código. Devuelve el código una sola vez; solo se guarda su huella.
create or replace function rescate_nuevo() returns text
language plpgsql set search_path = public, extensions as $$
declare alfabeto text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; c text := ''; i int;
begin
  for i in 1..16 loop c := c || substr(alfabeto, 1 + (get_byte(gen_random_bytes(1), 0) % 32), 1); end loop;
  insert into rescate (id, hash) values (1, crypt(c, gen_salt('bf'))) on conflict (id) do update set hash = excluded.hash, creado = now();
  return substr(c, 1, 4) || '-' || substr(c, 5, 4) || '-' || substr(c, 9, 4) || '-' || substr(c, 13, 4);
end $$;

revoke all on function pin_parte(text), alerta_acceso(text), f_rescate(jsonb), rescate_nuevo() from public, anon, authenticated;

-- 6. api(): cuenta los fallos por contador, avisa y atiende api_rescate -------------------------
-- (mantiene los errores internos ocultos del Paso 1)
create or replace function api(fn text, args jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb; msg text; det text; ctx text; st text; lid bigint; kk text; nn int;
begin
  begin
    if fn = 'api_rescate' then
      perform pg_advisory_xact_lock(4242);
      r := f_rescate(coalesce(args, '[]'::jsonb));
    else
      r := api_core(fn, coalesce(args, '[]'::jsonb));
    end if;
    return jsonb_build_object('ok', r);
  exception when others then
    st := sqlstate;
    get stacked diagnostics msg = message_text, det = pg_exception_detail, ctx = pg_exception_context;
    if det like 'fallo:%' then    -- PIN equivocado: se cuenta el intento aunque lo demás se deshaga
      foreach kk in array string_to_array(substr(det, 7), ';') loop
        perform fallo(kk);
        select i.n into nn from intentos i where i.k = kk;
        if kk = 'admG' and nn = 30 then
          perform alerta_acceso('Muchos intentos fallidos de PIN de despacho desde dispositivos nuevos: se bloquean los dispositivos nuevos '
                                || cfg_num('minBloqueo') || ' minutos. Los equipos ya conocidos siguen entrando.');
        elsif kk ~ '^c[^~]+$' and nn = cfg_num('maxIntentos') then
          perform alerta_acceso('Intentos fallidos repetidos con la cédula de ' || coalesce(nom_chofer(substr(kk, 2)), substr(kk, 2)) || ' desde un dispositivo nuevo.');
        end if;
      end loop;
    end if;
    if st = 'P0001' then
      return jsonb_build_object('error', msg);
    end if;
    if (select count(*) from log_errores where fecha > now() - interval '10 minutes') < 200 then
      insert into log_errores (quien, funcion, mensaje)
      values ('servidor', left(fn, 60), left(st || ' ' || msg || ' | ' || coalesce(ctx, ''), 600))
      returning id into lid;
    end if;
    return jsonb_build_object('error', 'Ocurrió un error interno. Avisa a Citikold' ||
                              case when lid is not null then ' (ref ' || lid || ')' else '' end || '.');
  end;
end $$;
grant execute on function public.api(text, jsonb) to anon, authenticated;

-- 7. Comprobación -------------------------------------------------------------------------------
do $$
begin
  if has_table_privilege('anon', 'public.dispositivos', 'SELECT') or has_table_privilege('authenticated', 'public.rescate', 'SELECT') then
    raise exception 'Paso 2 cancelado: las tablas nuevas quedaron abiertas';
  end if;
  if has_function_privilege('anon', 'public.f_rescate(jsonb)', 'EXECUTE') or has_function_privilege('anon', 'public.rescate_nuevo()', 'EXECUTE') then
    raise exception 'Paso 2 cancelado: funciones internas abiertas';
  end if;
  if not has_function_privilege('anon', 'public.api(text, jsonb)', 'EXECUTE') then
    raise exception 'Paso 2 cancelado: api() sin permiso';
  end if;
end $$;

commit;
notify pgrst, 'reload schema';

select 'Paso 2 aplicado. Ahora ejecuta:  select rescate_nuevo();' as resultado;
