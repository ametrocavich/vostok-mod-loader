## Items of missing mods in the game's own save files, found by their ext_resource paths.
## A save that names a missing item does not load, so Clean saves strips those items.

const _SAVE_CLASS_RE := '^\\[gd_resource [^\\]]*script_class="(\\w+)"'
const _EXT_PATH_RE := '(?m)^\\[ext_resource [^\\]]*path="([^"]+)"'
const _REF_RE := '(Ext|Sub)Resource\\("([^"]+)"\\)'
const _ARRAY_LINE_RE := '^(\\w+ = Array\\[[^\\]]*\\]\\()\\[(.*)\\](\\))$'

var _game_files := {}  # res:// paths in the game's pck, read on first use; empty if unreadable


# {path: text} of the game's own save files (the save classes in RTV_RESOURCE_SERIALIZED_SKIP).
func _vanilla_saves() -> Dictionary:
	var saves := {}
	for file: String in DirAccess.get_files_at("user://"):
		var text := FileAccess.get_file_as_string("user://" + file) if file.ends_with(".tres") else ""
		var save_class := RegEx.create_from_string(_SAVE_CLASS_RE).search(text)
		if save_class != null and RTV_RESOURCE_SERIALIZED_SKIP.has(save_class.get_string(1) + ".gd"):
			saves["user://" + file] = text
	return saves


# {save path: [res:// paths that neither the game nor an enabled mod ships]}. A mod disabled in
# the launcher is still mounted this session, so only the game's own file list can tell it apart.
func _missing_items_in_saves() -> Dictionary:
	var found := {}
	var shipped := {}
	var saves := _vanilla_saves()
	for path: String in saves:
		var missing := []
		for p in _save_item_paths(saves[path]):
			if not p.begins_with("res://") or _is_game_file(p):
				continue
			if shipped.is_empty():
				shipped = _paths_of_enabled_mods()
			if not shipped.has(p):
				missing.append(p)
		if not missing.is_empty():
			found[path] = missing
	return found


func _is_game_file(path: String) -> bool:
	if _game_files.is_empty():
		for entry in _parse_pck_file_list(_locate_game_pck()):
			# The pck lists resources as <name>.remap and compiled scripts as .gdc.
			var file := ("res://" + entry.trim_prefix("res://").trim_prefix("/")).trim_suffix(".remap")
			if file.ends_with(".gdc"):
				file = file.trim_suffix(".gdc") + ".gd"
			_game_files[file] = true
	return _game_files.has(path) if not _game_files.is_empty() else ResourceLoader.exists(path)


# {save path: [paths]} of the items in `mod_paths` (what one mod ships) that the saves hold.
func _items_in_saves(mod_paths: Dictionary) -> Dictionary:
	var found := {}
	var saves := _vanilla_saves()
	for path: String in saves:
		var held := _save_item_paths(saves[path]).filter(func(p: String) -> bool: return mod_paths.has(p))
		if not held.is_empty():
			found[path] = held
	return found


func _save_item_paths(text: String) -> Array[String]:
	var paths: Array[String] = []
	for m in RegEx.create_from_string(_EXT_PATH_RE).search_all(text):
		paths.append(m.get_string(1))
	return paths


func _paths_of_enabled_mods() -> Dictionary:
	var paths := {}
	for entry in _ui_mod_entries:
		if entry["enabled"]:
			paths.merge(_entry_paths(entry))
	return paths


# Every res:// path the mod ships.
func _entry_paths(entry: Dictionary) -> Dictionary:
	var paths := {}
	if entry["ext"] == "folder":
		_list_files(entry["full_path"], "res://", paths)
	elif entry["ext"] == "pck":
		for p in _parse_pck_file_list(entry["full_path"]):
			paths[p if p.begins_with("res://") else "res://" + p.trim_prefix("/")] = true
	else:
		paths = read_mod_config(entry["full_path"])["files"]
	return paths


func _list_files(disk_dir: String, res_dir: String, out: Dictionary) -> void:
	var dir := DirAccess.open(disk_dir)
	if dir == null:
		return
	for sub in dir.get_directories():
		_list_files(disk_dir.path_join(sub), res_dir + sub + "/", out)
	for file in dir.get_files():
		out[res_dir + file] = true


# The save text without the items at `gone`; "" when a reference to one is not of a shape handled.
# Removed: their ext_resource lines, the SlotData that holds one as itemData, and every array entry naming them.
func _strip_gone_items(text: String, gone: Array) -> String:
	var lines := text.split("\n")
	var gone_ids := {}
	var dead_slots := {}
	var slot_id := ""
	for line in lines:
		if line.begins_with("[ext_resource ") and gone.has(_attr(line, "path")):
			gone_ids[_attr(line, "id")] = true
		elif line.begins_with("["):
			slot_id = _attr(line, "id") if line.begins_with("[sub_resource ") else ""
		elif slot_id != "" and line.begins_with("itemData = ExtResource(") and gone_ids.has(line.get_slice('"', 1)):
			dead_slots[slot_id] = true

	var ref_re := RegEx.create_from_string(_REF_RE)
	var array_re := RegEx.create_from_string(_ARRAY_LINE_RE)
	var out := PackedStringArray()
	var in_dead_slot := false
	for line in lines:
		if line.begins_with("["):
			in_dead_slot = line.begins_with("[sub_resource ") and dead_slots.has(_attr(line, "id"))
			if line.begins_with("[ext_resource ") and gone_ids.has(_attr(line, "id")):
				continue
		elif not in_dead_slot:
			var array := array_re.search(line)
			if array != null:
				var kept := []
				for item in array.get_string(2).split(", ", false):
					if not _is_removed(item, ref_re, gone_ids, dead_slots):
						kept.append(item)
				line = array.get_string(1) + "[" + ", ".join(kept) + "]" + array.get_string(3)
			if _is_removed(line, ref_re, gone_ids, dead_slots):
				return ""
		if not in_dead_slot:
			out.append(line)
	return "\n".join(out)


# Whether the text names a removed ext_resource or a removed SlotData.
func _is_removed(text: String, ref_re: RegEx, gone_ids: Dictionary, dead_slots: Dictionary) -> bool:
	for ref in ref_re.search_all(text):
		if (dead_slots if ref.get_string(1) == "Sub" else gone_ids).has(ref.get_string(2)):
			return true
	return false


# The value of key="..." in a resource header line.
func _attr(line: String, key: String) -> String:
	return line.get_slice(key + '="', 1).get_slice('"', 0)


# Cleans each scanned save after copying it to <name>.pre_clean_<unix time>. Returns the files cleaned.
func _clean_saves(scan: Dictionary) -> int:
	var cleaned := 0
	var stamp := str(int(Time.get_unix_time_from_system()))
	for path: String in scan:
		var clean := _strip_gone_items(FileAccess.get_file_as_string(path), scan[path])
		if clean == "":
			_log_warning("[Saves] " + path.get_file() + " has references that cannot be removed; left as is")
			continue
		DirAccess.copy_absolute(path, path + ".pre_clean_" + stamp)
		if not _static_write_cfg_atomic(path, clean):
			_log_warning("[Saves] could not write " + path.get_file() + ": " + _static_cfg_write_error)
			continue
		_log_info("[Saves] removed %d missing item path(s) from %s" % [scan[path].size(), path.get_file()])
		cleaned += 1
	return cleaned


# res://mods/<name>/... gives <name>; any other path gives its file name.
func _mod_names(scan: Dictionary) -> PackedStringArray:
	var names := {}
	for paths: Array in scan.values():
		for p: String in paths:
			var parts := p.trim_prefix("res://").split("/")
			names[parts[1] if parts[0] == "mods" and parts.size() > 2 else p.get_file()] = true
	var list := PackedStringArray(names.keys())
	list.sort()
	return list


func _confirm_clean_saves(scan: Dictionary) -> bool:
	var d := ConfirmationDialog.new()
	d.title = "Clean saves"
	d.ok_button_text = "Clean"
	d.dialog_text = "Remove the items of %s from %d save file(s)?\n\nThis cannot be undone. Each file is copied to <name>.pre_clean_<time> first, but the game never restores from that copy." % [
			", ".join(_mod_names(scan)), scan.size()]
	_attach_ui_dialog(d)
	style_dialog_danger_button(d.get_ok_button())
	return await _await_dialog_choice(d)


# After removing missing mods: offers to clean the saves that still hold their items.
func _offer_clean_saves() -> void:
	var scan := _missing_items_in_saves()
	if not scan.is_empty() and await _confirm_clean_saves(scan):
		_clean_saves(scan)
