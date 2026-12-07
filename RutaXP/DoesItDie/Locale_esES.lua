-- DoesItDie: Spanish (esES) spell descriptions and names. Registers itself with Locale.lua.
-- Ported from PR #6 (13Karl). The Spanish patterns only see descriptions the English and German ones didn't
-- read (languages run in .toc order), and can't match their text (they need "durante N s", "daño", "Remate", "Otorga").
--
-- Names and wording checked against Wowhead Forever's Spanish pages (wowhead.com/forever/es); not verified on a
-- Spanish client yet. How it differs from English:
--   * the school follows the amount: "40 p. de daño de las Sombras durante 12 s."; no school is physical
--   * numbers: "1.314" is a thousand three hundred and fourteen, "1,5 s" is one point five seconds

local _, ns = ...
ns = ns.DoesItDie
if not ns then return end

local PHYSICAL = 1

-- School words as they follow "p. de daño" ("de las Sombras", "Arcano"). Pirofrío (Frostfire) first, before
-- the schools it combines.
local SCHOOLS = {
    { "Pirofrío", 4 + 16 }, { "Sombras", 32 }, { "Fuego", 4 }, { "Naturaleza", 8 }, { "Escarcha", 16 },
    { "Arcano", 64 }, { "Sagrado", 2 },
}
local function schoolFromWords(words)
    for _, entry in ipairs(SCHOOLS) do
        if words:find(entry[1], 1, true) then return entry[2] end
    end
    return PHYSICAL
end

-- Spanish names of the spells in DoesItDie.lua's name-keyed tables. Names the client reports by spell ID are
-- added at load anyway (Locale.lua), so these mostly matter for spells without a known ID and for the tests.
local NAMES = {
    ["Serpent Sting"] = { "Aguijón de serpiente" },
    ["Fireball"] = { "Bola de Fuego" },
    ["Pyroblast"] = { "Piroexplosión" },
    ["Frostfire Bolt"] = { "Descarga de Pirofrío" },
    ["Insect Swarm"] = { "Enjambre de insectos" },
    ["Curse of Agony"] = { "Maldición de Agonía" },
    ["Bane of Agony"] = { "Terror de agonía" },
    ["Holy Fire"] = { "Fuego Sagrado" },
    ["Rip"] = { "Destripar" },
    ["Rupture"] = { "Ruptura" },
    ["Siphon Life"] = { "Succionar vida" },
    ["Rain of Fire"] = { "Lluvia de Fuego" },
    ["Hellfire"] = { "Piroinferno" },
    ["Blizzard"] = { "Ventisca" },
    ["Flamestrike"] = { "Fogonazo" },
    ["Consecration"] = { "Consagración" },
    ["Hurricane"] = { "Huracán" },
    ["Volley"] = { "Lluvia" },
    ["Drain Life"] = { "Drenar vida" },
    ["Drain Soul"] = { "Drenar alma" },
    ["Drain Mana"] = { "Drenar maná" },
    ["Health Funnel"] = { "Cauce de salud" },
    ["Mind Flay"] = { "Despelleje mental" },
    ["Arcane Missiles"] = { "Misiles Arcanos" },
    ["Starshards"] = { "Fragmentos estelares" },
    ["Immolation Trap"] = { "Trampa de inmolación" },
    ["Explosive Trap"] = { "Trampa explosiva" },
    ["Wyvern Sting"] = { "Picadura de dracoleón" },
}

-- Thousands separator and decimal comma: "1.314" -> "1314", "1,5 s" -> "1.5 s".
local function normalize(desc)
    return (desc:gsub("(%d)%.(%d%d%d)", "%1%2"):gsub("(%d),(%d)", "%1.%2"))
end

-- "Remate que inflige daño en el tiempo...: 1 punto: 44 de daño durante 12 s." (Destripar)
local function isFinisher(desc)
    return desc:find("^Remate") ~= nil
end

-- "Otorga 1 punto de combo." (Garrote) or "Otorga 1 p. de combo." (Golpe siniestro).
local function comboPointsAwarded(desc)
    return tonumber(desc:match("Otorga (%d+) puntos? de combo") or desc:match("Otorga (%d+) p%. de combo"))
end

-- Finishers list a DoT per combo point: "1 punto: 44 de daño durante 12 s." (Destripar),
-- "1 punto: 25 p. de daño durante 8 s" (Ruptura).
local function parseFinisher(desc, comboPoints)
    local byPoints, highest = {}, 0
    for pointsText, amount, secs in desc:gmatch("(%d+) puntos?%s*:%s*(%d+)%D-durante (%d+%.?%d*) s") do
        local points = tonumber(pointsText)
        byPoints[points] = { total = tonumber(amount), duration = tonumber(secs) }
        highest = math.max(highest, points)
    end
    if highest == 0 then return nil end
    local entry = byPoints[math.max(1, math.min(comboPoints, highest))] or byPoints[highest]
    return entry.total, PHYSICAL, entry.duration
end

local function parseDot(desc, comboPoints)
    desc = normalize(desc)
    if isFinisher(desc) then return parseFinisher(desc, comboPoints or 5) end
    -- Poisons ("Cubre un arma con veneno...") and heals over time ("Cura el objetivo en 45 p. ... durante 15 s.").
    if desc:find("[Cc]ubre un arma") or desc:find("^Cura") then return nil end

    --   "causando 40 p. de daño de las Sombras durante 12 s."           (Corrupción)
    --   "15 p. de daño de Fuego más durante 15 s."                       (Inmolar)
    --   "un daño extra de 48 p. durante 9 s."                            (Arañazo)
    -- The amount is the last number before "durante", and must read as an amount ("p." or "de daño" after it,
    -- not "40% durante" as in Seccionar) of damage. Takes the last such clause, like the English parser.
    local total, school, duration
    for pos, amount, words, secs in desc:gmatch("()(%d+)(%D-)durante (%d+%.?%d*) s") do
        local isAmount = words:find("^%s*p%.") or words:find("^%s*de daño")
        local isDamage = words:find("daño") or desc:sub(math.max(1, pos - 20), pos - 1):find("daño")
        if isAmount and isDamage then
            total, school, duration = tonumber(amount), schoolFromWords(words), tonumber(secs)
        end
    end
    if total and duration > 0 then return total, school, duration end

    -- "Transfiere 11 p. de salud del objetivo al taumaturgo cada 3 s. Dura 30 s." (Succionar vida)
    local amount, words, every = desc:match("(%d+)(%D-)cada (%d+%.?%d*) s")
    local lasts = desc:match("[Dd]ura (%d+%.?%d*) s")
    if amount and every and lasts and (words:find("daño") or words:find("salud")) then
        every, lasts = tonumber(every), tonumber(lasts)
        if every > 0 and lasts > 0 then
            return tonumber(amount) * math.floor(lasts / every + 0.5), schoolFromWords(words), lasts, every
        end
    end
end

-- RutaXP: Spanish options, preview and chat commands.
local STRINGS = {
    ["%d learned tick sizes"] = "%d valores de daño aprendidos",
    ["%d, every %gs (%gs)"] = "%d, cada %g s (%g s)",
    ["(%d-%d shown; scroll for more)"] = "(del %d al %d, desplázate para ver más)",
    ["/did - open the options window"] = "/did - Abre las opciones.",
    ["/did debug - toggle echoing the trace log (casts, ticks, estimates) to chat"] = "/did debug - Activa o desactiva el registro en el chat de lanzamientos, pulsos y estimaciones.",
    ["/did exec [percent] - test showing when the target is below 20% (or the given percent); again to stop"] = "/did exec [porcentaje] - Prueba el aviso cuando al objetivo le quede menos del 20% de salud o del porcentaje indicado. Repite el comando para terminar.",
    ["/did line - toggle health bar markers on/off"] = "/did line - Activa o desactiva los marcadores de las barras de salud.",
    ["/did plates - check what the addon can reach on visible nameplates (logged)"] = "/did plates - Registra los elementos que el addon detecta en las placas de nombre visibles.",
    ["/did reset - forget learned tick sizes"] = "/did reset - Borra los valores de daño por pulso aprendidos.",
    ["/did skull - show the kill icon for 5 seconds to check its position"] = "/did skull - Muestra el icono de muerte durante 5 s para comprobar su posición.",
    ["/did ticks - show learned tick sizes"] = "/did ticks - Muestra los valores de daño por pulso aprendidos.",
    ["1 learned tick size"] = "1 valor de daño aprendido",
    ["A bright flare on the marker's edge when a DoT lands."] = "Muestra un destello en el borde del marcador al aplicar un efecto de daño periódico.",
    ["Above the health bar"] = "Encima de la barra de salud",
    ["Advanced"] = "Avanzado",
    ["Always (real ticks only)"] = "Siempre (solo pulsos reales)",
    ["Animates the diagonal stripes fill."] = "Anima las rayas diagonales del relleno.",
    ["Auto (game client)"] = "Automático (idioma del juego)",
    ["Black"] = "Negro",
    ["Bonus"] = "Extra",
    ["Boss skull"] = "Calavera de jefe",
    ["By spell school"] = "Por escuela de magia",
    ["Centered on the bar"] = "En el centro de la barra",
    ["Classic"] = "Clásico",
    ["Click where the kill icon should go (you may need to move this window). Right-click cancels."] = "Haz clic donde quieras colocar el icono de muerte. Si hace falta, mueve esta ventana. Haz clic derecho para cancelar.",
    ["Click your target's health bar (you may need to move this window). Right-click cancels."] = "Haz clic en la barra de salud de tu objetivo. Si hace falta, mueve esta ventana. Haz clic derecho para cancelar.",
    ["Color"] = "Color",
    ["Combo"] = "Combo",
    ["Combo points"] = "Puntos de combo",
    ["Copy from Marker tab"] = "Copiar de Marcador",
    ["Copy from Nameplates tab"] = "Copiar de Placas",
    ["Count crits"] = "Incluir golpes críticos",
    ["Cyan"] = "Cian",
    ["Dash length"] = "Longitud del trazo",
    ["Dashed"] = "Discontinuo",
    ["Dashes (8px)"] = "Guiones (8 px)",
    ["Debug"] = "Depuración",
    ["Diagonal stripes"] = "Rayas diagonales",
    ["Different color per DoT"] = "Un color por efecto",
    ["Dividers between DoTs"] = "Separar los efectos",
    ["DoT colors"] = "Colores del daño periódico",
    ["DoT damage"] = "Daño periódico",
    ["DoTs finish it: the kill icon shows"] = "Daño letal. Se muestra el icono.",
    ["Dots (2px)"] = "Puntos (2 px)",
    ["Draws a marker (and optionally the kill icon) on every enemy nameplate with your DoTs on it, in its own look below."] = "Muestra el marcador en la placa de nombre de cada enemigo al que hayas aplicado daño periódico. También puedes mostrar el icono de muerte. Ajusta su aspecto aquí.",
    ["Draws the marker (and optionally the kill icon) on your focus's health bar, for your DoTs on it, in its own look below. /cast [@focus] macros put the DoT on your focus. For another addon's focus frame, see the Advanced tab."] = "Muestra el marcador de daño periódico en la barra de salud de tu foco. También puedes mostrar el icono de muerte. Las macros con /cast [@focus] aplican el efecto al foco. Si usas el marco de otro addon, configúralo en Avanzado.",
    ["Echo trace log to chat"] = "Mostrar el registro en el chat",
    ["Effects"] = "Efectos",
    ["English"] = "Inglés",
    ["English text"] = "Texto en inglés",
    ["Estimate during casting"] = "Estimar durante el lanzamiento",
    ["Estimates your DoTs' damage with their usual crits included (the average) instead of none. Closer on average, but the kill icon can show for a target that survives when the ticks don't crit."] = "Incluye el promedio de tus golpes críticos en la estimación del daño periódico. El cálculo suele ser más preciso, pero el objetivo podría sobrevivir aunque aparezca el icono de muerte si los pulsos no son críticos.",
    ["Fade in from left"] = "Degradado desde la izquierda",
    ["Fill color"] = "Color de relleno",
    ["Fill opacity"] = "Opacidad del relleno",
    ["Fill style"] = "Estilo de relleno",
    ["Fine dots (1px)"] = "Puntos finos (1 px)",
    ["Flash"] = "Destello",
    ["Flash on new DoT"] = "Destello al aplicar un efecto",
    ["Flat"] = "Liso",
    ["Focus"] = "Foco",
    ["Focus bar in use"] = "Barra de foco en uso",
    ["Focus health bar"] = "Barra de salud del foco",
    ["For unit frame addons that replace Blizzard's focus frame. Focus something, click Pick, then click its health bar. Leave empty for Blizzard's, or EllesmereUI's when it shows its own focus frame."] = "Si otro addon sustituye el marco de foco de Blizzard, fija un foco, pulsa «Elegir» y haz clic en su barra de salud. Deja el campo vacío para usar el marco de Blizzard o el de EllesmereUI cuando esté visible.",
    ["For unit frame addons that replace Blizzard's target frame. Target something, click Pick, then click its health bar. Or type the frame's name (/fstack shows it). The bar must fill left to right. Leave empty for Blizzard's, or EllesmereUI's when it shows its own target frame."] = "Si otro addon sustituye el marco de objetivo de Blizzard, selecciona un objetivo, pulsa «Elegir» y haz clic en su barra de salud. También puedes escribir el nombre del marco que muestra /fstack. La barra debe llenarse de izquierda a derecha. Deja el campo vacío para usar el marco de Blizzard o el de EllesmereUI cuando esté visible.",
    ["Forget all"] = "Borrar todo",
    ["Forget this tick size"] = "Olvidar este valor de daño",
    ["Full duration"] = "Daño total del efecto",
    ["Gently pulses the icon while it's showing."] = "Hace que el icono lata suavemente mientras está visible.",
    ["Glow"] = "Resplandor",
    ["Glow size"] = "Tamaño del resplandor",
    ["Gold"] = "Dorado",
    ["Green"] = "Verde",
    ["Green checkmark"] = "Marca de verificación verde",
    ["Health bar in use"] = "Barra de salud en uso",
    ["Health bar texture"] = "Textura de barra de salud",
    ["Horizontal offset"] = "Desplazamiento horizontal",
    ["Icon"] = "Icono",
    ["Icon horizontal offset"] = "Desplazamiento horizontal del icono",
    ["Icon vertical offset"] = "Desplazamiento vertical del icono",
    ["In combat: the marker and kill icon are showing on your target. The preview resumes after combat."] = "Estás en combate. El marcador y el icono de muerte se muestran en tu objetivo. La vista previa volverá al salir del combate.",
    ["Inside the bar, right end"] = "Dentro de la barra, a la derecha",
    ["Juicy"] = "Intenso",
    ["Kill icon"] = "Icono de muerte",
    ["Kill icon in use"] = "Icono de muerte en uso",
    ["Kill icon position"] = "Posición del icono de muerte",
    ["Kill icon size"] = "Tamaño del icono de muerte",
    ["Kill icon spot"] = "Anclaje del icono de muerte",
    ["Learned from this spell's ticks on your targets; used instead of the tooltip's number, which leaves out spell power and attack power."] = "Este valor se aprende del daño que inflige cada pulso a tus objetivos. Sustituye a la cifra de la descripción, que omite el poder con hechizos y el poder de ataque.",
    ["Learned per tick"] = "Daño real por pulso",
    ["Learned tick sizes"] = "Daño por pulso aprendido",
    ["Left of the bar"] = "A la izquierda de la barra",
    ["Left of the health bar"] = "A la izquierda de la barra",
    ["Live preview"] = "Vista previa",
    ["Long dashes (16px)"] = "Guiones largos (16 px)",
    ["Marker"] = "Marcador",
    ["Marker and kill icon"] = "Marcador e icono de muerte",
    ["Marker only"] = "Solo marcador",
    ["Marks the damage your DoTs still have to deal on the target's health bar. If the health ends inside it, the target dies."] = "Marca en la barra de salud el daño que aún infligirán tus efectos periódicos, como sangrados y quemaduras. Si el marcador cubre toda la salud restante, se prevé que el objetivo muera.",
    ["Minimal"] = "Básico",
    ["Most nameplate addons' health bars are found automatically (Plater, EllesmereUI, Platynator, ...). If the marker doesn't show on yours, type the keys from Blizzard's nameplate to its bar, like unitFrame.healthBar. /did plates logs what each plate uses. Leave empty for automatic."] = "El addon detecta automáticamente las barras de salud de Plater, EllesmereUI, Platynator y otros. Si no ves el marcador, escribe la ruta desde la placa de Blizzard hasta su barra, por ejemplo unitFrame.healthBar. Usa /did plates para registrar la ruta de cada placa. Deja el campo vacío para la detección automática.",
    ["Mottled Boar"] = "Jabalí jaspeado",
    ["Nameplate"] = "Placa",
    ["Nameplate bar in use"] = "Barra de placa en uso",
    ["Nameplate health bar"] = "Barra de salud de la placa",
    ["Nameplates"] = "Placas",
    ["Never (estimate straight away)"] = "Nunca (estimar al instante)",
    ["No DoTs on the target"] = "Sin daño periódico en el objetivo",
    ["No settings match."] = "No se han encontrado ajustes.",
    ["None"] = "Ninguno",
    ["Nothing learned yet. Tick sizes are learned as your DoTs tick on your targets."] = "Aún no hay datos. El addon aprende cuánto daño inflige cada pulso a tus objetivos.",
    ["Off"] = "Desactivado",
    ["One color (fill color)"] = "Un color (el del relleno)",
    ["One color, or one segment per DoT colored by spell school or with a different color each."] = "Usa un solo color o divide el marcador en segmentos, uno por cada efecto. Puedes asignar un color a cada escuela de magia o a cada efecto.",
    ["Open DoesItDie options"] = "Abrir opciones de DoesItDie",
    ["open tab"] = "abrir pestaña",
    ["Orange"] = "Naranja",
    ["Outline"] = "Contorno",
    ["Outline color"] = "Color del contorno",
    ["Outline opacity"] = "Opacidad del contorno",
    ["Outline thickness"] = "Grosor del contorno",
    ["Per tick"] = "Por pulso",
    ["Pick"] = "Elegir",
    ["Picked %s."] = "Se ha seleccionado %s.",
    ["Pink"] = "Rosa",
    ["Pixels right (+) or left (-) of the chosen position."] = "Píxeles a la derecha (+) o a la izquierda (-) de la posición elegida.",
    ["Pixels right (+) or left (-) of the portrait's center (or the custom spot's, see Advanced)."] = "Píxeles a la derecha (+) o a la izquierda (-) del centro del retrato o del anclaje elegido en Avanzado.",
    ["Pixels up (+) or down (-) from the chosen position."] = "Píxeles hacia arriba (+) o hacia abajo (-) desde la posición elegida.",
    ["Pixels up (+) or down (-) from the portrait's center (or the custom spot's, see Advanced)."] = "Píxeles hacia arriba (+) o hacia abajo (-) desde el centro del retrato o del anclaje elegido en Avanzado.",
    ["Position"] = "Posición",
    ["Presets"] = "Preajustes",
    ["Prints each DoT cast, matched tick and estimate to chat."] = "Muestra en el chat cada lanzamiento de daño periódico, los pulsos detectados y las estimaciones.",
    ["Pulse"] = "Latido",
    ["Pulse outline"] = "Contorno pulsante",
    ["Purple"] = "Morado",
    ["Raid bar texture"] = "Textura de barra de banda",
    ["Raid skull"] = "Calavera de banda",
    ["Red"] = "Rojo",
    ["Red X"] = "Aspa roja",
    ["Remaining DoT damage next to the health bar (a per-DoT breakdown with DoT colors)."] = "Muestra el daño periódico pendiente junto a la barra de salud. Si usas varios colores, verás el daño de cada efecto por separado.",
    ["Remaining damage of two sample DoTs, in % of the target's max health."] = "Daño pendiente de dos efectos de ejemplo, en % de la salud máxima del objetivo.",
    ["Reset"] = "Restablecer",
    ["Reset this tab"] = "Reiniciar pestaña",
    ["Right of the health bar"] = "A la derecha de la barra",
    ["Scroll stripes"] = "Animar rayas",
    ["Search settings"] = "Buscar ajustes",
    ["Settings have their own window with a live preview. You can also type /did."] = "Los ajustes se abren en una ventana con vista previa. También puedes escribir /did.",
    ["Shift-click to link it in chat."] = "Haz Mayús + clic para enlazarlo en el chat.",
    ["Shine every"] = "Intervalo entre brillos",
    ["Shine sweep"] = "Barrido de brillo",
    ["Short dashes (4px)"] = "Guiones cortos (4 px)",
    ["Show damage marker"] = "Mostrar marcador de daño",
    ["Show damage text"] = "Mostrar cifra de daño",
    ["Show icon on portrait"] = "Mostrar icono en el retrato",
    ["Show on focus frame"] = "Mostrar en el marco de foco",
    ["Show on nameplates"] = "Mostrar en las placas",
    ["Shows a DoT with a cast time while you're still casting it. Once the cast lands the normal estimate takes over; an interrupted or failed cast removes it."] = "Muestra el daño periódico previsto mientras lanzas el hechizo. Cuando impacta, se aplica la estimación habitual. Si el lanzamiento falla o se interrumpe, se retira la previsión.",
    ["Shows an icon over the target's portrait when your DoTs on it will kill it."] = "Muestra un icono sobre el retrato del objetivo cuando se prevé que tus efectos de daño periódico acaben con él.",
    ["Simulate fight"] = "Simular combate",
    ["Size"] = "Tamaño",
    ["Smooth motion"] = "Movimiento suave",
    ["Soft halo in the outline color."] = "Añade un halo suave del color del contorno.",
    ["Solid"] = "Continuo",
    ["Spark"] = "Chispa",
    ["Spell"] = "Hechizo",
    ["Stop"] = "Detener",
    ["Sunglasses"] = "Gafas de sol",
    ["Survives by %d%% of its health"] = "Sobrevive con un %d%% de salud",
    ["Target health"] = "Salud objetivo",
    ["Target health bar"] = "Barra de salud del objetivo",
    ["Test"] = "Prueba",
    ["Text"] = "Texto",
    ["The kill icon on the target's portrait means your DoTs will kill it."] = "El icono de muerte en el retrato indica que se prevé que tu daño periódico acabe con el objetivo.",
    ["The language of this window and the addon's messages. Auto follows your game client. Changes apply after /reload."] = "Elige el idioma de esta ventana y de los mensajes del addon. «Automático» usa el idioma del juego. Escribe /reload para aplicar los cambios.",
    ["The marker grows in when it appears and glides to new values instead of jumping."] = "El marcador crece al aparecer y se desplaza suavemente cuando cambia el daño previsto.",
    ["The next cast starts from the tooltip again and learns it anew."] = "El próximo lanzamiento usará la cifra de la descripción hasta que se vuelva a medir el daño real.",
    ["The window language changes after a /reload."] = "Escribe /reload para cambiar el idioma de la ventana.",
    ["Ticks"] = "Pulsos",
    ["Tooltip"] = "Base",
    ["Tooltip per tick"] = "Daño por pulso según la descripción",
    ["Total"] = "Total",
    ["Used when DoT colors is set to one color."] = "Se usa al elegir «Un color» en «Colores del daño periódico».",
    ["Vertical offset"] = "Desplazamiento vertical",
    ["View"] = "Ver",
    ["Wait for first tick"] = "Esperar al primer pulso",
    ["What each DoT really ticks for, learned from your casts and used instead of its tooltip. Tooltips leave out spell power and attack power: Bonus is how much more yours do. Hover a spell for details, shift-click to link it."] = "El addon aprende cuánto daño inflige cada pulso. «Base» es el daño de la descripción, que omite el poder con hechizos y el poder de ataque. «Extra» es el daño adicional. Pasa el cursor sobre un hechizo para ver los detalles o haz Mayús + clic para enlazarlo.",
    ["What each of your DoTs really ticks for, learned from earlier casts, next to what its tooltip says. Reset forgets them all."] = "Compara el daño por pulso aprendido de tus lanzamientos con el de la descripción. «Restablecer» borra todos los valores aprendidos.",
    ["When unsure"] = "En caso de duda",
    ["Where the kill icon is centered (e.g. the custom frame's portrait). Empty: Blizzard's portrait, or EllesmereUI's when its target frame shows one; else the health bar in use. Fine-tune with the offsets on the Kill icon tab."] = "Elige dónde centrar el icono de muerte, por ejemplo en un retrato personalizado. Si lo dejas vacío, se usará el retrato de Blizzard o el de EllesmereUI, si está visible. Si no hay retrato, se usará la barra de salud activa. Ajusta la posición en la pestaña Icono de muerte.",
    ["Whether a new DoT counts before its first tick lands. \"When unsure\" waits for finishers with unknown combo points and spells the addon hasn't seen tick yet."] = "Decide si se cuenta el daño de un efecto antes del primer pulso. «En caso de duda» espera cuando se desconocen los puntos de combo de un remate o aún no se ha registrado ningún pulso del hechizo.",
    ["While this window is open, the marker and kill icon are drawn here instead of on your target."] = "Mientras esta ventana esté abierta, el marcador y el icono de muerte se mostrarán aquí en lugar de en tu objetivo.",
    ["White"] = "Blanco",
    ["Window language"] = "Idioma de la ventana",
    ["%s preset applied."] = "Se ha aplicado el preajuste «%s».",
    ["Couldn't create the options panel; slash commands still work (/did help)."] = "No se ha podido crear el panel de opciones. Puedes seguir usando los comandos de chat (/did help).",
    ["Debug OFF."] = "Depuración desactivada.",
    ["Debug ON."] = "Depuración activada.",
    ["Frame pick cancelled."] = "Selección de marco cancelada.",
    ["Health bar markers OFF."] = "Marcadores de salud desactivados.",
    ["Health bar markers ON."] = "Marcadores de salud activados.",
    ["Kill icon test for 5 seconds: one icon ON the portrait (the real one) and one ABOVE it (plain test)."] = "Prueba de 5 s. El icono real aparece EN el retrato y el de prueba, ENCIMA.",
    ["Learned tick sizes cleared."] = "Se han borrado los valores de daño por pulso aprendidos.",
    ["Nothing to pick there."] = "No hay ningún elemento seleccionable en ese punto.",
    ["Target frame health bar not found; health bar markers unavailable."] = "No se ha encontrado la barra de salud del objetivo. No se pueden mostrar los marcadores.",
    ["Target portrait not found; kill icon shown beside the target frame."] = "No se ha encontrado el retrato del objetivo. El icono de muerte aparecerá junto al marco del objetivo.",
    ["That frame has no name to save, so it can't be found again after a reload. Try the frame around it, or type a path."] = "Este marco no tiene nombre y no se podrá localizar al recargar la interfaz. Prueba a seleccionar el marco que lo contiene o escribe la ruta.",
    ["%s: its tooltip has no damage number this addon can read."] = "No se ha podido leer el daño en la descripción de %s.",
    ["%s: no combo points, so no icon."] = "No se muestra el icono de %s porque no tienes puntos de combo.",
    ["/did exec - show the execute icon for 5 seconds and what its hit is estimated at"] = "/did exec - Muestra el icono de remate durante 5 s e indica el daño estimado del golpe.",
    ["Adds your party members' DoTs to the marker and kill icon, and sends them yours. Each of you needs DoesItDie with this on. Open world only: paused in dungeons and boss fights."] = "Incluye el daño periódico del grupo en el marcador y el icono de muerte y comparte el tuyo. Todos debéis tener DoesItDie con esta opción activa. Solo funciona en el mundo abierto. Se pausa en mazmorras y combates contra jefes.",
    ["Execute"] = "Remate",
    ["From the left"] = "Desde la izquierda",
    ["From the right"] = "Desde la derecha",
    ["Marker fills"] = "Dirección del marcador",
    ["Nameplate icon size"] = "Tamaño del icono en la placa",
    ["Nameplate icon position"] = "Posición del icono en la placa",
    ["Nameplate horizontal offset"] = "Desplazamiento horizontal en la placa",
    ["Nameplate vertical offset"] = "Desplazamiento vertical en la placa",
    ["No estimate."] = "Sin estimación.",
    ["No execute ability found (Execute, Hammer of Wrath, Shadow Word: Death, Shadowburn, Ferocious Bite or Eviscerate)."] = "No se ha encontrado ninguna de estas habilidades de remate (Ejecutar, Martillo de cólera, Palabra de las Sombras: muerte, Quemadura de las Sombras, Mordedura feroz o Eviscerar).",
    ["Party DoT color"] = "Color del daño periódico del grupo",
    ["Party members' DoTs, in every DoT color mode."] = "Se aplica al daño periódico de tus compañeros en todos los modos de color.",
    ["Same as the health bar"] = "Igual que la barra de salud",
    ["Share DoTs with party"] = "Compartir daño periódico con el grupo",
    ["Show execute icon"] = "Mostrar icono de remate",
    ["Shows your execute or finisher (Execute, Hammer of Wrath, Shadow Word: Death, Shadowburn, Ferocious Bite or Eviscerate) above the portrait when its hit would kill the target. Finishers use your current combo points. The hit is estimated low (from the tooltip, then learned from the damage meter after each fight), so it may show a little late but shouldn't show too early."] = "Muestra sobre el retrato el icono de la habilidad que podría matar al objetivo de un golpe (Ejecutar, Martillo de cólera, Palabra de las Sombras: muerte, Quemadura de las Sombras, Mordedura feroz o Eviscerar). Los remates usan tus puntos de combo actuales. El addon estima el daño a la baja, primero con la descripción y luego con los datos del medidor de daño tras cada combate. El aviso puede llegar algo tarde para evitar que aparezca antes de tiempo.",
    ["The execute icon is switched off (options, Execute tab)."] = "El icono de remate está desactivado. Puedes activarlo en la pestaña Remate de las opciones.",
    ["The same icon beside every enemy nameplate your execute would kill. Finishers only on your target's plate, since combo points are your target's."] = "Muestra el mismo icono junto a la placa de cada enemigo al que podrías matar de un golpe. Los remates que consumen puntos de combo solo se muestran en tu objetivo, al que pertenecen esos puntos.",
    ["Which end of the health bar the marker covers. Choose From the right if your focus frame's health drains to the right."] = "Elige en qué extremo de la barra comienza el marcador. Si la salud de tu foco se reduce hacia la derecha, elige «Desde la derecha».",
    ["Which end of the health bar the marker covers. Choose From the right if your nameplate addon's health drains to the right."] = "Elige en qué extremo de la barra comienza el marcador. Si la salud de las placas se reduce hacia la derecha, elige «Desde la derecha».",
    ["/did party - party DoTs: who's sharing and whether their DoTs match your target (logged)"] = "/did party - Registra quién comparte su daño periódico y qué efectos del grupo coinciden con tu objetivo.",
    ["/did procs - procs and poisons: what's drawn (/did procs test draws one of your own DoTs that way)"] = "/did procs - Indica qué efectos automáticos y venenos se muestran. Usa /did procs test para probarlo con uno de tus efectos.",
    ["Draws DoTs you don't cast yourself from their real debuff, after the marker: Deadly Poison, Explosive Trap, Flamestrike's burn and spread Devouring Plague. A kill icon shows at their end when they finish the target. The portrait's kill icon and the number don't count them. English clients only."] = "Muestra tras el marcador el daño de efectos que se aplican de forma indirecta, según el perjuicio activo (Veneno mortal, Trampa explosiva, la quemadura de Fogonazo y la propagación de Peste devoradora). Si bastan para matar al objetivo, aparece un icono de muerte al final del segmento. La cifra de daño y el icono del retrato no los incluyen. Solo funciona con el juego en inglés.",
    ["For unit frame addons that replace Blizzard's target frame. Target something, click Pick, then click its health bar. Or type the frame's name (/fstack shows it). The bar must fill sideways. Leave empty for Blizzard's, or EllesmereUI's when it shows its own target frame."] = "Si otro addon sustituye el marco de objetivo de Blizzard, selecciona un objetivo, pulsa «Elegir» y haz clic en su barra de salud. También puedes escribir el nombre del marco que muestra /fstack. La barra debe llenarse en horizontal. Deja el campo vacío para usar el marco de Blizzard o el de EllesmereUI cuando esté visible.",
    ["Which end of the target's health bar the marker covers. Choose From the right if your target frame's health drains to the right (EllesmereUI can reverse it)."] = "Elige en qué extremo de la barra comienza el marcador. Si la salud de tu objetivo se reduce hacia la derecha, elige «Desde la derecha». EllesmereUI permite invertir la barra.",
    ["Procs test ON: one of your own DoTs is drawn from its aura after the marker (so it's counted twice). /did procs test again turns it off."] = "Prueba de efectos automáticos activa. Uno de tus efectos se muestra también tras el marcador a partir de su aura, así que se cuenta dos veces. Vuelve a escribir /did procs test para terminar.",
    ["Procs test: no test DoT for your class."] = "No hay ningún efecto periódico de prueba para tu clase.",
    ["Procs test OFF."] = "Prueba de efectos automáticos desactivada.",
    ["Procs and poisons: %s. Drawing: %s."] = "Efectos automáticos y venenos %s. Efectos visibles (%s).",
    ["on"] = "activados",
    ["off"] = "desactivados",
    ["nothing for your class and spells"] = "ninguno para tu clase y tus hechizos",
    ["Procs and poisons (experimental)"] = "Efectos automáticos y venenos (experimental)",
    ["Target marker fills"] = "Dirección del marcador del objetivo",
}

ns.locale.register({
    tag = "esES",
    label = "Español",
    strings = STRINGS,
    parseDot = parseDot,
    isFinisher = function(desc) return isFinisher(normalize(desc)) end,
    comboPointsAwarded = comboPointsAwarded,
    names = NAMES,
})
