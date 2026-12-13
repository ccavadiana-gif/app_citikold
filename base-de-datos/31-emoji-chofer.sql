-- 31 · Emoji de usuario del chofer: cada chofer elige un emoji (único, de una lista fija) que ve en su app.
-- Aditivo: 1 columna + 1 índice único + 3 funciones nuevas + 2 casos en api_core + 'emoji' en driver_state.
-- No cambia nombre, cédula ni PIN: el emoji solo es un avatar. Idempotente.

alter table choferes add column if not exists emoji text not null default '';
create unique index if not exists choferes_emoji on choferes (emoji) where emoji <> '';

-- Lista fija (40). El servidor solo acepta estos.
create or replace function emojis_permitidos() returns text[] language sql immutable as $$
  select array['🦁','🐯','🐻','🐼','🦊','🐺','🦅','🦉','🐬','🦈','🐢','🐙','🦄','🐲','🦖','🦍','🐘','🦏','🐊','🦂',
               '⚽','🏀','🏈','⚾','🎾','🏐',
               '🏆','🎯','🚀','⭐','🔥','⚡','🌞','🌙','🌈','🍀','🎸','🎲','🧩','🍔'] $$;

-- Lista para pintar la pantalla: todos los emojis, los ya tomados por OTROS y el mío.
create or replace function f_emoji_lista(p_chofer text) returns jsonb language sql stable as $$
  select jsonb_build_object(
    'lista',   to_jsonb(emojis_permitidos()),
    'tomados', (select coalesce(jsonb_agg(emoji), '[]') from choferes where emoji <> '' and id <> p_chofer),
    'mio',     (select emoji from choferes where id = p_chofer)) $$;

-- Elegir o cambiar (el anterior queda libre). '' lo quita.
create or replace function f_emoji_elegir(p_chofer text, p_emoji text) returns jsonb language plpgsql as $$
declare em text := coalesce(p_emoji, '');
begin
  if em <> '' and not (em = any (emojis_permitidos())) then perform e('Ese emoji no está en la lista.'); end if;
  begin
    update choferes set emoji = em where id = p_chofer;
  exception when unique_violation then
    perform e('Ese emoji ya lo eligió otro chofer. Escoge otro.');
  end;
  return f_emoji_lista(p_chofer);
end $$;

revoke all on function emojis_permitidos(), f_emoji_lista(text), f_emoji_elegir(text, text) from public, anon, authenticated;

-- api_core: casos nuevos sin reescribir el resto. Requieren cédula/PIN del chofer (igual que api_driverState).
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m text := E'  when ''api_login'', ''api_driverState'' then';
begin
  if d like '%api_emojiElegir%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador api_login no único'; end if;
  d := replace(d, m, E'  when ''api_emojiLista'' then perform chk(a ->> 0, a ->> 1); return f_emoji_lista(a ->> 0);\n'
                  || E'  when ''api_emojiElegir'' then perform chk(a ->> 0, a ->> 1); return f_emoji_elegir(a ->> 0, a ->> 2);\n' || m);
  execute d;
end $$;

-- driver_state: se agrega 'emoji' al estado que recibe el chofer.
do $$
declare d text := pg_get_functiondef('public.driver_state(text)'::regprocedure); m text := E'''ver'', cfg(''appVersion'')';
begin
  if d like '%''emoji''%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador ver no único'; end if;
  execute replace(d, m, E'''emoji'', (select emoji from choferes where id = p_chofer), ' || m);
end $$;
revoke all on function driver_state(text) from public, anon, authenticated;

-- Rollback (si hiciera falta): drop index choferes_emoji; alter table choferes drop column emoji;
--   y volver a ejecutar 07-progreso-semanal.sql y la última versión de api_core.
