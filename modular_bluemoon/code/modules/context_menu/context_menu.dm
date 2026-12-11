/mob
	var/datum/context_menu/active_context_menu
	// ПКМ зажат как модификатор ЛКМ. Его отпускание пропускаем.
	var/right_button_chorded = FALSE

/client
	// Подсказка про клики по строкам списка клетки уже показана.
	var/context_menu_pile_hint_shown = FALSE

/client/proc/preload_context_menu()
	if(!prefs || prefs.use_byond_context_menu || prefs.context_menu_option("renderer") != "html")
		return
	var/menu_control = context_menu_html_control(prefs.context_menu_style)
	if(!context_menu_page_sent_at?[menu_control])
		addtimer(CALLBACK(src, PROC_REF(send_context_menu_page), menu_control), CONTEXT_MENU_HTML_PAGE_GRACE * 2, TIMER_UNIQUE)

// Используем кнопку, которая вызвала событие. ЛКМ при зажатой ПКМ тоже приходит с right=1.
/proc/is_context_menu_click(list/modifiers, menu_on_right_click)
	return (!!modifiers[SHIFT_CLICK] != menu_on_right_click) && modifiers[RIGHT_CLICK] && !modifiers[CTRL_CLICK] && !modifiers[ALT_CLICK] && !modifiers[MIDDLE_CLICK] && !modifiers["context_menu"] && (!modifiers["button"] || modifiers["button"] == "right")

// Отбрасываем остаточный клик после перетаскивания. ЛКМ при зажатой ПКМ остаётся действием.
/proc/click_is_drag_leftover(list/modifiers)
	return modifiers[DRAG] && !(modifiers[DRAG] == "right" && modifiers["button"] == "left")

// ПКМ не запускает автоклик и эффекты удержания ЛКМ у предметов.
/proc/mouse_event_is_right_button(params)
	return findtext(params, "button=right") != 0

/// ЛКМ при зажатом ПКМ запоминается; следующий клик самим ПКМ - его отпускание, оно ничего не делает
/mob/proc/swallow_right_button_release(params)
	if(!findtext(params, "right=1"))
		return FALSE
	if(findtext(params, "button=right"))
		if(right_button_chorded)
			right_button_chorded = FALSE
			return TRUE
		return FALSE
	if(findtext(params, "button="))
		right_button_chorded = TRUE
	return FALSE

/datum/preferences/proc/set_context_menu_type(use_byond)
	if(isnull(use_byond) || !(use_byond in list(FALSE, TRUE)))
		return FALSE
	use_byond_context_menu = use_byond
	save_pref_var("use_byond_context_menu")
	return TRUE

/client/proc/set_context_menu_type(use_byond)
	if(use_byond == prefs?.use_byond_context_menu || !prefs?.set_context_menu_type(use_byond))
		return
	show_popup_menus = prefs.use_byond_context_menu
	mob?.close_context_menu("settings")
	ensure_keys_set()
	preload_context_menu()
	GLOB.context_menu_stats.record_change(src, "тип меню", prefs.use_byond_context_menu ? "меню BYOND" : "меню действий")

/client/verb/toggle_right_click_mode()
	set category = "OOC"
	set name = "Режим ПКМ"
	set desc = "Выбрать тип контекстного меню"
	choose_context_menu_type()

/client/proc/choose_context_menu_type()
	if(!prefs)
		return
	var/static/list/options = list("Меню действий", "Меню BYOND")
	var/current = prefs.use_byond_context_menu ? "Меню BYOND" : "Меню действий"
	var/choice = tgui_input_list(mob, "Какое меню открывать? У призрака меню открывается по ПКМ, у остальных — по Shift+ПКМ.", "Контекстное меню", options, current)
	if(choice && !QDELETED(src))
		set_context_menu_type(choice == "Меню BYOND")

/mob/proc/open_context_menu(atom/target, params)
	close_context_menu("reopen")
	if(QDELETED(target))
		return
	// клик по клетке, которую игрок не видит (за стеной, в темноте, вне обзора), click_catcher передаёт турфу с catcher=1:
	// меню BYOND там ничего не показывало, и это не должно, иначе список клетки - рентген
	if(params2list(params)["catcher"])
		return
	active_context_menu = new /datum/context_menu(src, target, params)
	if(active_context_menu.empty)
		QDEL_NULL(active_context_menu)
		return
	GLOB.context_menu_stats.record_open(src, params2list(params), active_context_menu.open_kind)
	return active_context_menu

/// reason - почему закрыли, для статистики брошенных меню; clicked_atom - по чему был клик, закрывший меню
/mob/proc/close_context_menu(reason, atom/clicked_atom)
	if(active_context_menu)
		active_context_menu.close_reason ||= reason
		if(clicked_atom)
			active_context_menu.closed_on_target = active_context_menu.is_own_atom(clicked_atom)
		qdel(active_context_menu)

/**
 * Меню действий у курсора.
 *
 * Пункты - обычные клики с модификаторами и интентом, вербы и колбэки.
 * Открывается сразу по объекту под курсором, остальные объекты клетки - пунктом «Другие на клетке».
 * По полу с вещами, а с настройкой open_with = tile - всегда, когда есть из чего выбрать, сперва список клетки.
 */
/datum/context_menu
	var/mob/user
	/// Клиент, которому показано меню: в Logout у моба клиента уже нет, а экран и окно снять надо
	var/client/shown_client
	/// Атом, чьи действия показаны. null - список объектов клетки.
	var/atom/target
	/// Клетка клика, если на ней есть из чего выбирать
	var/turf/tile
	/// Игрок уже видел список клетки: из действий объекта к нему ведёт «Назад»
	var/tile_list_shown = FALSE
	/// Шапка вместо имени цели, например у списка одинаковых объектов
	var/header_text
	/// Разовые действия другими интентами, их показывает «Интенты…»
	var/list/datum/context_menu_entry/intent_entries = list()
	// Шапка текущей отрисовки. По клику можно выбрать тип контекстного меню.
	var/datum/context_menu_entry/menu_type_choice/header_entry
	/// Атом, по которому кликнули на самом деле: ему достаются icon-x/icon-y клика
	var/atom/clicked
	/// icon-x, icon-y и screen-loc исходного клика
	var/list/click_position
	var/list/datum/context_menu_entry/entries = list()
	var/page = 1
	/// «Ещё…» текущей страницы: его нет в entries, он собирается заново при каждой отрисовке
	var/datum/context_menu_entry/page/page_entry
	/// Левый верхний угол меню в пикселях от левого нижнего угла вьюпорта
	var/origin_x = 0
	var/origin_y = 0
	/// Ширина и левый край последней отрисовки
	var/width = CONTEXT_MENU_WIDTH
	var/left = 0
	var/list/atom/movable/screen/context_menu/screen_objects = list()
	/// Вид последней отрисовки по настройкам игрока: размер (1 = 100%), шрифт, непрозрачность строк, значки, зум карты, тема и прочее
	var/scale = 1
	var/smooth_font = TRUE
	var/row_alpha = 235
	var/show_icons = TRUE
	var/text_zoom = CONTEXT_MENU_DEFAULT_ZOOM
	var/font_id = "calibri"
	/// Цвета темы, GLOB.context_menu_themes
	var/list/theme
	var/density_padding = 0
	var/animation = "fade"
	var/hints_mode = "hover"
	var/position = "right"
	var/show_border = FALSE
	var/show_header = TRUE
	var/smooth_hover = TRUE
	/// Рисовать браузером (чёткий текст), а не maptext на карте
	var/use_html = TRUE
	/// Элемент скина браузерного меню: своё окно поверх остальных или элемент главного окна
	var/html_control = CONTEXT_MENU_HTML_POPUP_CONTROL
	/// Множитель длительности анимаций
	var/animation_speed = 1
	var/show_stripe = FALSE
	var/show_shadow = FALSE
	/// Щель между строками в пикселях
	var/row_gap = 0
	var/caps = FALSE
	var/text_outline = FALSE
	/// Пунктов действий на странице
	var/page_rows = CONTEXT_MENU_MAX_ROWS
	/// Цвет полоски: свой или темы
	var/accent
	/// Опасный пункт ждёт второго клика (confirm_danger)
	var/datum/context_menu_entry/confirm_entry
	var/confirm_danger = FALSE
	/// Когда закрываться на ходу: far, always, never
	var/close_on_move = "far"
	/// Отступ меню от курсора в пикселях карты
	var/cursor_offset = 4
	/// Звук открытия и выбора, ключ GLOB.context_menu_sounds
	var/menu_sound = "off"
	/// ЛКМ по вещи в списке клетки: take - взять сразу, actions - открыть её действия
	var/pile_click = "take"
	/// Пункт выбран и меню закрылось по делу; иначе закрытие считается брошенным меню в статистике
	var/chosen = FALSE
	/// Почему меню закрыли без выбора, для статистики: click, reopen, escape, moved, auto_close...
	var/close_reason
	/// По чему открыто (context_menu_target_kind или tile), когда, и закрыто ли кликом по тому же
	var/open_kind
	var/opened_at
	var/closed_on_target = FALSE
	/// Выбрать нечего, кроме «Осмотреть» и «Указать»: меню не показывается и в статистику не идёт
	var/empty = FALSE
	/// Анимация открытия уже была; листание её не повторяет
	var/opened = FALSE
	/// Объекты экрана по строкам, шапка первой: строка появляется целиком
	var/list/row_groups = list()
	/// Хоткей строки под курсором - плашкой сбоку меню
	var/list/atom/movable/screen/hint_objects = list()
	var/atom/movable/screen/context_menu/hint_row

/datum/context_menu/New(mob/user, atom/target, params)
	src.user = user
	clicked = target
	opened_at = world.time
	open_kind = context_menu_target_kind(target)
	var/list/modifiers = params2list(params)
	click_position = list()
	for(var/key in list("icon-x", "icon-y", "screen-loc"))
		if(modifiers[key])
			click_position[key] = modifiers[key]
	set_origin(modifiers["screen-loc"])
	// подсказки строк списка клетки собираются раньше первой отрисовки
	pile_click = context_menu_style_option(user.context_menu_prefs()?.context_menu_style, "pile_click")
	RegisterSignal(user, COMSIG_MOVABLE_MOVED, PROC_REF(on_user_moved))
	RegisterSignal(user, list(COMSIG_MOB_DEATH, COMSIG_MOB_LOGOUT), PROC_REF(on_user_lost))
	RegisterSignal(user, COMSIG_MOB_KEYDOWN, PROC_REF(on_key_down))
	shown_client = user.client
	if(shown_client)
		RegisterSignal(shown_client, COMSIG_PARENT_QDELETING, PROC_REF(on_user_lost))
	// гладкий шрифт рисуется под зум карты; окно могли растянуть с прошлого раза
	if(user.client && user.client.prefs?.context_menu_option("font") != "pixel")
		INVOKE_ASYNC(user.client, TYPE_PROC_REF(/client, refresh_context_menu_zoom))

	var/turf/target_turf = isturf(target) ? target : (isturf(target.loc) ? target.loc : null)
	if(target_turf && target != user)
		var/list/candidates = get_tile_candidates(target_turf)
		// кто выбрал сперва список клетки, получает его, как только на клетке есть из чего выбирать
		var/tile_first = !isturf(target) && length(candidates) > 1 && context_menu_style_option(user.context_menu_prefs()?.context_menu_style, "open_with") == "tile"
		// по полу и по предмету в большой куче нужен именно список: вещь ищут в нём, а не в действиях верхней
		if(tile_first || (isturf(target) && length(candidates)) || (isitem(target) && length(candidates) >= CONTEXT_MENU_PILE_MIN))
			tile = target_turf
			open_kind = "tile"
			show_tile()
			return
		if(!isturf(target) && length(candidates) > 1)
			tile = target_turf
	set_target(target)
	entries = build_entries(target)
	// голый пол и стену почти всегда бросали (10669: 45 из 47), ПКМ по ним ничего не открывает
	if(!has_actions())
		empty = TRUE
		return
	render()

/datum/context_menu/proc/menu_client()
	RETURN_TYPE(/client)
	return user?.client || shown_client

/// Есть что выбрать, кроме «Осмотреть» и «Указать», которые есть у всего
/datum/context_menu/proc/has_actions()
	for(var/datum/context_menu_entry/entry as anything in entries)
		if(!entry.filler)
			return TRUE
	return FALSE

/datum/context_menu/Destroy()
	if(user && !chosen && !empty)
		GLOB.context_menu_stats.record_abandon(user, close_reason || "other", open_kind, (world.time - opened_at) / 10, closed_on_target)
	if(user)
		if(user.active_context_menu == src)
			user.active_context_menu = null
	menu_client()?.screen -= screen_objects
	hide_hint()
	hide_html()
	QDEL_LIST(screen_objects)
	user = null
	shown_client = null
	target = null
	tile = null
	clicked = null
	entries = null
	page_entry = null
	intent_entries = null
	header_entry = null
	confirm_entry = null
	row_groups = null
	html_rows = null
	theme = null
	return ..()

/// Объекты клетки, из которых игрок выбирает: верхние первыми, мобы раньше вещей
/datum/context_menu/proc/get_tile_candidates(turf/T)
	var/list/candidates = list()
	for(var/atom/movable/thing as anything in T)
		if(thing == user || thing.mouse_opacity == MOUSE_OPACITY_TRANSPARENT || thing.invisibility > user.see_invisible || !thing.name)
			continue
		candidates += thing
	return sort_list(candidates, GLOBAL_PROC_REF(cmp_context_menu_order))

/// Список клетки; одинаковые объекты (тип и имя) от CONTEXT_MENU_GROUP_MIN штук - одной строкой со счётом, если игрок не отключил
/datum/context_menu/proc/show_tile()
	set_target(null)
	tile_list_shown = TRUE
	var/client/viewer = user.client
	if(viewer && pile_click == "take" && isliving(user) && !viewer.context_menu_pile_hint_shown)
		viewer.context_menu_pile_hint_shown = TRUE
		to_chat(viewer, span_notice("В списке клетки ЛКМ по вещи берёт её (занята рука - берёт вторая), ПКМ по строке - её действия. Можно вернуть, чтобы ЛКМ открывал действия, - настройки игры, раздел «Контекстное меню»."))
	header_text = null
	entries = list()
	var/list/same_things = list()
	var/list/candidates = get_tile_candidates(tile)
	var/list/style = user.context_menu_prefs()?.context_menu_style
	if(context_menu_style_option(style, "tile_sort") == "name")
		candidates = sort_list(candidates, GLOBAL_PROC_REF(cmp_context_menu_name))
	var/group_same = context_menu_style_option(style, "group_same")
	// вещь, по которой щёлкнули, - первой строкой: в куче её не надо искать
	if(clicked in candidates)
		candidates -= clicked
		candidates.Insert(1, clicked)
	for(var/atom/movable/thing as anything in candidates)
		var/key = "[thing.type]|[thing.name]"
		if(!same_things[key])
			same_things[key] = list()
		same_things[key] += thing
	for(var/key in same_things)
		var/list/atom/movable/things = same_things[key]
		var/atom/movable/first = things[1]
		if(group_same && length(things) >= CONTEXT_MENU_GROUP_MIN)
			entries += new /datum/context_menu_entry/pick_group("[context_menu_name(first.name)] ([length(things)])", null, CONTEXT_ENTRY_NORMAL, things)
			continue
		for(var/atom/movable/thing as anything in things)
			entries += new /datum/context_menu_entry/pick(context_menu_name(thing.name), pick_hint(thing), CONTEXT_ENTRY_NORMAL, thing)
	entries += new /datum/context_menu_entry/pick(context_menu_name(tile.name), pick_hint(tile), CONTEXT_ENTRY_NORMAL, tile)
	page = 1
	render()

/datum/context_menu/proc/show_group(datum/context_menu_entry/pick_group/group)
	set_target(null)
	header_text = group.name
	entries = list(new /datum/context_menu_entry/pick("Назад", null, CONTEXT_ENTRY_SERVICE, null))
	for(var/datum/weakref/ref as anything in group.refs)
		var/atom/movable/thing = ref.resolve()
		if(thing?.loc == tile)
			entries += new /datum/context_menu_entry/pick(context_menu_name(thing.name), pick_hint(thing), CONTEXT_ENTRY_NORMAL, thing)
	page = 1
	render()

/datum/context_menu/proc/show_admin_verbs()
	header_text = "Админ: [context_menu_name(target.name)]"
	entries = list(new /datum/context_menu_entry/back("Назад", null, CONTEXT_ENTRY_SERVICE))
	for(var/procpath/verb_path as anything in context_menu_admin_verbs_for(target, user.client?.verbs))
		entries += new /datum/context_menu_entry/admin_verb(verb_path.name, null, CONTEXT_ENTRY_NORMAL, verb_path)
	page = 1
	render()

/datum/context_menu/proc/show_target(atom/new_target)
	set_target(new_target)
	header_text = null
	entries = build_entries(new_target)
	page = 1
	render()

/datum/context_menu/proc/set_target(atom/new_target)
	if(target)
		UnregisterSignal(target, COMSIG_PARENT_QDELETING)
	target = new_target
	if(target)
		RegisterSignal(target, COMSIG_PARENT_QDELETING, PROC_REF(on_target_deleted))

/datum/context_menu/proc/choose(datum/context_menu_entry/entry)
	if(!(entry in entries) && entry != page_entry && entry != header_entry)
		return
	note_choice(context_menu_entry_kind(entry), entry.name)
	if(istype(entry, /datum/context_menu_entry/menu_type_choice))
		var/client/chooser_client = user.client
		chosen = TRUE
		qdel(src)
		if(chooser_client)
			INVOKE_ASYNC(chooser_client, TYPE_PROC_REF(/client, choose_context_menu_type))
		return
	if(istype(entry, /datum/context_menu_entry/intent_list))
		header_text = "Интенты: [context_menu_name(target.name)]"
		entries = list(new /datum/context_menu_entry/back("Назад", null, CONTEXT_ENTRY_SERVICE)) + intent_entries
		page = 1
		render()
		return
	if(istype(entry, /datum/context_menu_entry/pick_group))
		show_group(entry)
		return
	if(istype(entry, /datum/context_menu_entry/admin_list))
		show_admin_verbs()
		return
	if(istype(entry, /datum/context_menu_entry/back))
		show_target(target)
		return
	if(istype(entry, /datum/context_menu_entry/pick))
		var/datum/context_menu_entry/pick/pick_entry = entry
		var/atom/picked = pick_entry.picked_ref?.resolve()
		if(picked && (picked == tile || picked.loc == tile))
			show_target(picked)
		else
			show_tile()
		return
	if(istype(entry, /datum/context_menu_entry/page))
		page = page % page_count() + 1
		render()
		return
	// опасное действие по настройке - со второго клика: первый только переспрашивает
	if(confirm_danger && entry.style == CONTEXT_ENTRY_DANGER && confirm_entry != entry)
		confirm_entry = entry
		render()
		return
	play_menu_sound()
	var/mob/chooser = user
	var/atom/chosen_target = target
	chosen = TRUE
	qdel(src)
	if(QDELETED(chooser) || QDELETED(chosen_target))
		return
	entry.execute(chooser, chosen_target)

/datum/context_menu/proc/note_choice(kind, name)
	GLOB.context_menu_stats.record_choice(user, kind, name)

/// Закрывающий клик пришёлся по тому, по чему открыто меню, или по вещи из его списка клетки
/datum/context_menu/proc/is_own_atom(atom/thing)
	return thing == clicked || thing == target || (tile && (thing == tile || thing.loc == tile))

/// ЛКМ на помощи по тому, по чему открыто меню, закрывает его и проходит: игрок хотел просто кликнуть.
/// По мобу и на других интентах клик рядом с меню может быть промахом по строке - он только закрывает меню.
/datum/context_menu/proc/click_passes(atom/thing, list/modifiers)
	return modifiers["left"] && !modifiers["right"] && !ismob(thing) && user.a_intent == INTENT_HELP && is_own_atom(thing)

/// Ctrl, Shift или Alt по строке объекта из списка - тот же клик по самому объекту, без захода в его действия.
/// Осмотр оставляет список открытым: в куче осматривают подряд.
/datum/context_menu/proc/click_picked(datum/context_menu_entry/pick/entry, list/modifiers)
	if(!(entry in entries) || !(modifiers["ctrl"] || modifiers["shift"] || modifiers["alt"]))
		return FALSE
	var/atom/picked = entry.picked_ref?.resolve()
	if(!picked || (picked != tile && picked.loc != tile))
		return FALSE
	var/mob/chooser = user
	note_choice("pick_[modifiers["ctrl"] ? "ctrl" : (modifiers["alt"] ? "alt" : "shift")]", null)
	if(modifiers["shift"] && !modifiers["ctrl"] && !modifiers["alt"] && !modifiers["middle"] && !modifiers["right"])
		chooser.ShiftClickOn(picked)
		return TRUE
	var/list/click_modifiers = list("context_menu" = 1)
	for(var/key in list("ctrl", "shift", "alt", "middle", "right", "left"))
		if(modifiers[key])
			click_modifiers[key] = modifiers[key]
	chosen = TRUE
	qdel(src)
	INVOKE_ASYNC(chooser, TYPE_PROC_REF(/mob, CommonClickOn), picked, list2params(click_modifiers))
	return TRUE

/// Клик по строке меню: модификаторы по объекту из списка - клик по нему, ЛКМ по вещи из списка - взять, остальное - выбор пункта
/datum/context_menu/proc/click_row(datum/context_menu_entry/entry, list/modifiers)
	if(istype(entry, /datum/context_menu_entry/pick) && click_picked(entry, modifiers))
		return
	if(!modifiers["right"] && quick_take(entry))
		return
	choose(entry)

/// Вещь строки списка клетки, которую можно взять сразу; у строки одинаковых - первая из них
/datum/context_menu/proc/takeable_from_row(datum/context_menu_entry/entry)
	var/list/atom/things = list()
	if(istype(entry, /datum/context_menu_entry/pick))
		var/datum/context_menu_entry/pick/pick_entry = entry
		things += pick_entry.picked_ref?.resolve()
	else if(istype(entry, /datum/context_menu_entry/pick_group))
		var/datum/context_menu_entry/pick_group/group = entry
		for(var/datum/weakref/ref as anything in group.refs)
			things += ref.resolve()
	for(var/obj/item/item in things)
		if(item.loc == tile && context_menu_can_take(user, item))
			return item

/// ЛКМ по вещи в списке клетки берёт её: в куче за вещью приходят, её действия - на ПКМ по строке
/datum/context_menu/proc/quick_take(datum/context_menu_entry/entry)
	if(pile_click != "take" || !tile || !(entry in entries))
		return FALSE
	var/obj/item/item = takeable_from_row(entry)
	if(!item)
		return FALSE
	note_choice("pick_take", "Взять")
	play_menu_sound()
	var/mob/chooser = user
	chosen = TRUE
	qdel(src)
	context_menu_take(chooser, item)
	return TRUE

/// Подсказка строки объекта: что сделают клики с модификаторами прямо по ней
/datum/context_menu/proc/pick_hint(atom/thing)
	var/list/parts = list()
	if(!isliving(user))
		return "Shift - осмотреть"
	if(pile_click == "take" && isitem(thing))
		parts += "ЛКМ - взять, ПКМ - действия"
	if(ismovable(thing))
		var/atom/movable/movable = thing
		if(!movable.anchored)
			parts += "Ctrl - потянуть"
	parts += "Shift - осмотреть"
	return jointext(parts, ", ")

/// Вещь можно взять: рядом, не прикручена, не своя, и есть свободная рука - активная или вторая
/proc/context_menu_can_take(mob/user, obj/item/item)
	if(!isliving(user) || item.anchored || item.loc == user || !user.CanReach(item))
		return FALSE
	if(!user.get_active_held_item())
		return TRUE
	return iscarbon(user) && !user.get_inactive_held_item()

/// Берёт вещь как ЛКМ по ней; активная рука занята - сперва переключается на свободную
/proc/context_menu_take(mob/user, obj/item/item)
	if(QDELETED(user) || QDELETED(item) || !context_menu_can_take(user, item))
		return
	if(user.get_active_held_item())
		var/mob/living/carbon/carbon_user = user
		carbon_user.swap_hand(carbon_user.get_inactive_hand_index())
		if(user.get_active_held_item())
			return
	INVOKE_ASYNC(user, TYPE_PROC_REF(/mob, CommonClickOn), item, "left=1;context_menu=1")

/// Колесо над меню листает страницы: вниз - дальше
/datum/context_menu/proc/scroll(delta)
	var/pages = page_count()
	if(pages == 1 || !delta)
		return
	page = delta < 0 ? page % pages + 1 : (page + pages - 2) % pages + 1
	render()

/// Список объектов листают в поисках вещи, его страницы длиннее, чем у действий
/datum/context_menu/proc/rows_per_page()
	return target ? page_rows : CONTEXT_MENU_MAX_LIST_ROWS

/// Пункты, которые есть на каждой странице: «Админ…» не должен уезжать на вторую страницу за действиями
/datum/context_menu/proc/pinned_entries()
	. = list()
	// «Админ…» вверху и так на первой странице
	if(context_menu_style_option(user?.context_menu_prefs()?.context_menu_style, "admin_pos") == "top")
		return
	for(var/datum/context_menu_entry/admin_list/admin_entry in entries)
		. += admin_entry

/datum/context_menu/proc/page_count()
	var/list/pinned = pinned_entries()
	var/paged = length(entries - pinned)
	var/per_page = rows_per_page() - length(pinned)
	if(paged <= per_page)
		return 1
	return CEILING(paged / (per_page - 1), 1)

/// Пункты текущей страницы, с закреплёнными и «Ещё…» в конце, если страниц несколько
/datum/context_menu/proc/visible_entries()
	var/list/pinned = pinned_entries()
	var/list/paged = entries - pinned
	if(page_count() == 1)
		page_entry = null
		return paged + pinned
	var/per_page = rows_per_page() - length(pinned) - 1
	var/first = (page - 1) * per_page + 1
	. = paged.Copy(first, min(first + per_page, length(paged) + 1)) + pinned
	page_entry = new /datum/context_menu_entry/page("Ещё… ([page]/[page_count()])", "или колесо мыши", CONTEXT_ENTRY_SERVICE)
	. += page_entry

/// На ходу меню остаётся, пока его объект рядом и на том же уровне
/datum/context_menu/proc/on_user_moved(datum/source)
	SIGNAL_HANDLER
	var/turf/anchor = get_turf(target || tile)
	var/turf/user_turf = get_turf(user)
	if(close_on_move == "always" || !anchor || !user_turf || anchor.z != user_turf.z || (close_on_move == "far" && get_dist(user_turf, anchor) > CONTEXT_MENU_MAX_DISTANCE))
		close_reason = "moved"
		qdel(src)

/datum/context_menu/proc/play_menu_sound()
	var/sound_file = GLOB.context_menu_sounds[menu_sound]
	if(sound_file && user?.client)
		user.playsound_local(get_turf(user), sound_file, 25, FALSE)

/// Имя пункта на экране: переспрошенный опасный - с вопросом
/datum/context_menu/proc/entry_display_name(datum/context_menu_entry/entry)
	return entry == confirm_entry ? "Точно? [entry.name]" : entry.name

/datum/context_menu/proc/on_user_lost(datum/source)
	SIGNAL_HANDLER
	close_reason = "lost"
	qdel(src)

/datum/context_menu/proc/on_target_deleted(datum/source)
	SIGNAL_HANDLER
	if(tile && source != tile)
		show_tile()
		return
	close_reason = "target"
	qdel(src)

/datum/context_menu/proc/on_key_down(datum/source, key, client/user_client, full_key)
	SIGNAL_HANDLER
	if(key == "Escape")
		close_reason = "escape"
		qdel(src)

/// Имя объекта для строки меню: без \proper и \improper (capitalize иначе ломает первую букву) и с заглавной
/proc/context_menu_name(name)
	return capitalize(replacetext(replacetext(format_text(name), "\proper", ""), "\improper", ""))

/// Мобы первыми, дальше по алфавиту
/proc/cmp_context_menu_name(atom/movable/a, atom/movable/b)
	var/a_mob = ismob(a)
	var/b_mob = ismob(b)
	if(a_mob != b_mob)
		return b_mob - a_mob
	return sorttext(context_menu_name(b.name), context_menu_name(a.name))

/proc/cmp_context_menu_order(atom/movable/a, atom/movable/b)
	var/a_mob = ismob(a)
	var/b_mob = ismob(b)
	if(a_mob != b_mob)
		return b_mob - a_mob
	if(a.plane != b.plane)
		return b.plane - a.plane
	return b.layer - a.layer
