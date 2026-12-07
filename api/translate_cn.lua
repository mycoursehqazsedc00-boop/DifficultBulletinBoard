-- translate_cn.lua
-- Chinese (Simplified) -> English translation pipeline for DifficultBulletinBoard
--
-- Pipeline (applied in order):
--   1. WoWTranslate User Dict / Ranked Cache / Shared Dict (if WoWTranslate is loaded)
--   2. Hyperlink protection & item-link localization (via WoWTranslate_GetItemName if loaded)
--   3. Plain-text item names (WoWTranslate_ReplaceItemNames if loaded)
--   4. Phrase pass  - ordered rules from dict_cn_phrases
--   5. WoWTranslate Glossary partial pass (if loaded)
--   6. Misc pass    - byte-offset greedy longest-match from dict_cn_misc (if CJK remains)
--
-- Dependencies loaded before this file (per TOC order):
--   api/utils.lua           - DBB2.api.ContainsCJK
--   api/dict_cn_phrases.lua
--   api/dict_cn_misc.lua

local string_gsub   = string.gsub
local string_find   = string.find
local string_len    = string.len
local string_byte   = string.byte
local string_sub    = string.sub
local table_getn    = table.getn
local table_insert  = table.insert
local table_sort    = table.sort
local table_concat  = table.concat

-- Bounded session memoization for identical raw messages (auto-resets on incomingToLang change)
local _translateMemo = {}
local _translateMemoCount = 0
local _translateMemoLang = nil
local TRANSLATE_MEMO_MAX = 200

local function EnsureTranslateMemoLang()
  local lang = (WoWTranslateDB and WoWTranslateDB.incomingToLang) or "en"
  if _translateMemoLang ~= lang then
    _translateMemo = {}
    _translateMemoCount = 0
    _translateMemoLang = lang
  end
  return lang
end

local function SetTranslateMemo(raw, val)
  EnsureTranslateMemoLang()
  if _translateMemo[raw] == nil then
    if _translateMemoCount >= TRANSLATE_MEMO_MAX then
      _translateMemo = {}
      _translateMemoCount = 0
    end
    _translateMemoCount = _translateMemoCount + 1
  end
  _translateMemo[raw] = val
end

-- =====================================================
-- UTF-8 & HYPERLINK HELPERS
-- =====================================================

local function utf8_charlen(str, i)
  local b = string_byte(str, i)
  if not b       then return 1 end
  if b < 128    then return 1 end
  if b < 192    then return 1 end
  if b < 224    then return 2 end
  if b < 240    then return 3 end
  return 4
end

local function LocalizeItemHyperlink(fullLink)
  if type(WoWTranslate_GetItemName) ~= "function" then
    return fullLink
  end
  local _, _, colorCode, itemIdStr, restData = string_find(fullLink, "^|c(%x%x%x%x%x%x%x%x)|Hitem:(%d+):([^|]*)|h%[")
  local hasColor = true
  if not itemIdStr then
    hasColor = false
    _, _, itemIdStr, restData = string_find(fullLink, "^|Hitem:(%d+):([^|]*)|h%[")
  end
  if not itemIdStr then
    return fullLink
  end
  local itemId = tonumber(itemIdStr)
  if not itemId then
    return fullLink
  end
  local itemName = WoWTranslate_GetItemName(itemId)
  if not itemName or itemName == "" then
    return fullLink
  end
  if DBB2 and DBB2.perf then
    DBB2.perf.wtItemLinkHits = DBB2.perf.wtItemLinkHits + 1
  end
  if hasColor then
    return "|c" .. colorCode .. "|Hitem:" .. itemIdStr .. ":" .. restData .. "|h[" .. itemName .. "]|h|r"
  else
    return "|Hitem:" .. itemIdStr .. ":" .. restData .. "|h[" .. itemName .. "]|h"
  end
end

-- Splits text into { { type = "text"|"link", content = string }, ... }
local function SegmentLinks(text)
  local segments = {}
  local len = string_len(text)
  local pos = 1

  while pos <= len do
    local colorStart = string_find(text, "|c%x%x%x%x%x%x%x%x|H", pos)
    local plainStart = string_find(text, "|H", pos, true)
    local linkStart = nil

    if colorStart and (not plainStart or colorStart <= plainStart) then
      linkStart = colorStart
    elseif plainStart then
      linkStart = plainStart
    end

    if not linkStart then
      if pos <= len then
        table_insert(segments, { type = "text", content = string_sub(text, pos) })
      end
      break
    end

    local displayStart = string_find(text, "|h%[", linkStart)
    local displayEnd = displayStart and string_find(text, "%]|h", displayStart) or nil
    if not displayEnd then
      -- Not a well-formed hyperlink; emit up to linkStart + 1 as text and continue
      table_insert(segments, { type = "text", content = string_sub(text, pos, linkStart + 1) })
      pos = linkStart + 2
    else
      if linkStart > pos then
        table_insert(segments, { type = "text", content = string_sub(text, pos, linkStart - 1) })
      end
      local linkEnd = displayEnd + 2
      if string_sub(text, linkEnd + 1, linkEnd + 2) == "|r" then
        linkEnd = linkEnd + 2
      end
      local rawLink = string_sub(text, linkStart, linkEnd)
      table_insert(segments, { type = "link", content = LocalizeItemHyperlink(rawLink) })
      pos = linkEnd + 1
    end
  end

  return segments
end

-- Reconstructs a WoWTranslate cached string (which uses http://ph.wt/N placeholders)
-- with the localized hyperlinks from segments.
local function ReconstructWithLinks(segments, translatedText)
  local linkContents = {}
  local linkCount = 0
  for _, seg in ipairs(segments) do
    if seg.type == "link" then
      linkCount = linkCount + 1
      linkContents[linkCount] = seg.content
    end
  end
  if linkCount == 0 then
    return translatedText
  end
  local work = translatedText
  for i = 1, linkCount do
    local ph1 = "http://ph.wt/" .. i
    local ph2 = "https://ph.wt/" .. i
    local ph3 = "http://ph .wt/" .. i
    local ph4 = "http: //ph.wt/" .. i
    local s, e = string_find(work, ph1, 1, true)
    if not s then s, e = string_find(work, ph2, 1, true) end
    if not s then s, e = string_find(work, ph3, 1, true) end
    if not s then s, e = string_find(work, ph4, 1, true) end
    if s then
      work = string_sub(work, 1, s - 1) .. linkContents[i] .. string_sub(work, e + 1)
    else
      work = work .. " " .. linkContents[i]
    end
  end
  return work
end

-- =====================================================
-- PHRASE PASS
-- =====================================================

local _phrasesNormalized = false

local function ReplaceGroupCompXY(a, b)
  local have = tonumber(a) or 0
  local need = tonumber(b) or 0
  return "need " .. need .. " more (" .. have .. "/" .. (have + need) .. ") "
end

local function apply_phrases(text)
  if not dict_cn_phrases then return text end
  local count = table_getn(dict_cn_phrases)
  if not _phrasesNormalized then
    for i = 1, count do
      local rule = dict_cn_phrases[i]
      if rule.cn and type(rule.en) == "string" and string_sub(rule.en, -1) ~= " " then
        rule.en = rule.en .. " "
      end
    end
    _phrasesNormalized = true
  end
  for i = 1, count do
    local rule = dict_cn_phrases[i]
    if rule.cn and rule.en then
      text = string_gsub(text, rule.cn, rule.en)
    end
  end
  text = string_gsub(text, "(%d+)=(%d+)", ReplaceGroupCompXY)
  return text
end

-- =====================================================
-- MISC PASS (byte-offset greedy longest-match, zero inner concat)
-- =====================================================

local _misc_by_first = nil

local function build_misc_index()
  if _misc_by_first then return end
  _misc_by_first = {}
  if not dict_cn_misc then return end
  for cn, en in pairs(dict_cn_misc) do
    local byteLen = string_len(cn)
    if byteLen > 0 then
      local clen = utf8_charlen(cn, 1)
      local first = string_sub(cn, 1, clen)
      if not _misc_by_first[first] then
        _misc_by_first[first] = {}
      end
      local trans = en
      if type(trans) == "string" and string_sub(trans, -1) ~= " " then
        trans = trans .. " "
      end
      table_insert(_misc_by_first[first], { cn = cn, en = trans, byteLen = byteLen })
    end
  end
  for _, bucket in pairs(_misc_by_first) do
    table_sort(bucket, function(a, b)
      if a.byteLen ~= b.byteLen then
        return a.byteLen > b.byteLen
      end
      return a.cn < b.cn
    end)
  end
end

local function apply_misc(text)
  if not dict_cn_misc then return text end
  build_misc_index()

  local len = string_len(text)
  local out = {}
  local pos = 1

  while pos <= len do
    local clen = utf8_charlen(text, pos)
    local ch = string_sub(text, pos, pos + clen - 1)
    local bucket = _misc_by_first[ch]
    local matched = false

    if bucket then
      local bCount = table_getn(bucket)
      for b = 1, bCount do
        local entry = bucket[b]
        local klen = entry.byteLen
        if pos + klen - 1 <= len then
          if string_sub(text, pos, pos + klen - 1) == entry.cn then
            table_insert(out, entry.en)
            pos = pos + klen
            matched = true
            break
          end
        end
      end
    end

    if not matched then
      table_insert(out, ch)
      pos = pos + clen
    end
  end

  return table_concat(out)
end

-- Translates a single plain-text (non-hyperlink) segment.
-- When WoWTranslate is installed, delegates to WoWTranslate's O(textLen) Integer Prefix Bucket
-- Glossary + 5,834-item index and skips DBB2's redundant 245-gsub phrase/misc passes.
local function TranslateTextSegment(seg)
  if not seg or seg == "" then return seg end
  if not DBB2.api.ContainsCJK(seg) then
    return seg
  end

  local hasWT = (type(WoWTranslate_CheckGlossaryPartial) == "function")
  if hasWT then
    if type(WoWTranslate_CheckGlossaryExact) == "function" then
      local exact = WoWTranslate_CheckGlossaryExact(seg)
      if exact then
        if DBB2 and DBB2.perf then DBB2.perf.wtGlossaryHits = DBB2.perf.wtGlossaryHits + 1 end
        return exact
      end
    end
    local partial = WoWTranslate_CheckGlossaryPartial(seg, true)
    if partial then
      if DBB2 and DBB2.perf then DBB2.perf.wtGlossaryHits = DBB2.perf.wtGlossaryHits + 1 end
      return partial
    end
    return seg
  end

  -- Offline fallback when WoWTranslate is not installed
  local result = apply_phrases(seg)
  if DBB2.api.ContainsCJK(result) then
    result = apply_misc(result)
  end
  return result
end

-- =====================================================
-- PUBLIC API
-- =====================================================

function DBB2.api.TranslateCN(message)
  if not message or message == "" then
    return message
  end

  local activeTarget = EnsureTranslateMemoLang()
  local memo = _translateMemo[message]
  if memo ~= nil then
    return memo
  end

  -- Fast path: if no CJK and no item link to localize, return as-is
  local hasCJK = DBB2.api.ContainsCJK(message)
  local hasItemLink = string_find(message, "|Hitem:", 1, true) ~= nil
  if not hasCJK and not hasItemLink then
    return message
  end

  -- Tier 1 (Hub v3): Always resolve English here so DBB2's English category tags match
  -- even when WoWTranslateDB.incomingToLang is "ko"/"es" (display upgrades asynchronously via ON_TRANSLATED).
  if hasCJK and type(WoWTranslate_LookupSync) == "function" then
    local syncOut, resolved = WoWTranslate_LookupSync(message, "en")
    if resolved and syncOut and syncOut ~= "" then
      local out = string_gsub(syncOut, "%s+", " ")
      out = string_gsub(out, "%s+$", "")
      if DBB2 and DBB2.perf then
        DBB2.perf.wtCacheHits = DBB2.perf.wtCacheHits + 1
      end
      if DBB2 and DBB2.Trace then
        DBB2:Trace("TRANSLATE", "wt_hub_sync hit: " .. string_sub(out, 1, 60))
      end
      if activeTarget == "en" then
        SetTranslateMemo(message, out)
      end
      return out
    end
  end

  local segments = SegmentLinks(message)

  -- Translate only text segments; hyperlinks stay protected and item links are localized
  local outParts = {}
  for _, seg in ipairs(segments) do
    if seg.type == "link" then
      table_insert(outParts, seg.content)
    else
      table_insert(outParts, TranslateTextSegment(seg.content))
    end
  end
  local result = table_concat(outParts)

  -- Post-translation cleanup
  result = string_gsub(result, "%s+", " ")
  result = string_gsub(result, "%s+$", "")

  if activeTarget == "en" then
    SetTranslateMemo(message, result)
  end

  return result
end

-- [ UpgradeMessageTranslation ]
-- Lazily upgrades a CJK-origin stored message if WoWTranslate has since cached
-- an async DLL translation (or user added a /wt fix entry).
-- Returns true if the message was upgraded.
function DBB2.api.UpgradeMessageTranslation(msgObj)
  if not msgObj or not msgObj._hasCJKOrigin or msgObj._wtUpgraded then
    return false
  end
  if type(WoWTranslate_CacheGet) ~= "function" then
    return false
  end
  local raw = msgObj._rawMessage
  if not raw or raw == "" then
    return false
  end
  local activeTarget = (WoWTranslateDB and WoWTranslateDB.incomingToLang) or "en"
  local wtKey = (type(WoWTranslate_GetCacheKeyForTarget) == "function")
    and WoWTranslate_GetCacheKeyForTarget(raw, activeTarget) or raw
  local cached, found = WoWTranslate_CacheGet(wtKey)
  if not found or not cached or cached == "" then
    return false
  end
  local segments = SegmentLinks(raw)
  local upgraded = ReconstructWithLinks(segments, cached)
  upgraded = string_gsub(upgraded, "%s+", " ")
  upgraded = string_gsub(upgraded, "%s+$", "")
  if upgraded ~= "" and upgraded ~= msgObj.message then
    -- Preserve English text for category matching when displaying non-English target (KO/ES)
    if activeTarget ~= "en" and not msgObj._catText then
      msgObj._catText = msgObj.message
    end
    _translateMemo[raw] = upgraded
    msgObj.message = upgraded
    msgObj._catCache = nil
    msgObj._cleanLower = nil
    msgObj._wtUpgraded = true
    if DBB2 and DBB2.perf then
      DBB2.perf.wtAsyncUpgrades = DBB2.perf.wtAsyncUpgrades + 1
    end
    if DBB2 and DBB2.Trace then
      DBB2:Trace("TRANSLATE", "lazy wt_cache upgrade: " .. string_sub(upgraded, 1, 60))
    end
    return true
  end
  msgObj._wtUpgraded = true
  return false
end

-- [ RequestAsyncTranslation ]
-- If a CJK-origin message still has untranslated CJK characters after local passes,
-- optionally queues an async WoWTranslate_API.Translate request (only when the DLL
-- queue has spare capacity) and updates the stored message + visible UI on completion.
function DBB2.api.RequestAsyncTranslation(msgObj)
  if not msgObj or not msgObj._hasCJKOrigin or msgObj._wtRequested then
    return false
  end
  if type(WoWTranslate_API) ~= "table" or type(WoWTranslate_API.IsAvailable) ~= "function" then
    return false
  end
  if not WoWTranslate_API.IsAvailable() then
    return false
  end
  local raw = msgObj._rawMessage
  if not raw or raw == "" then
    return false
  end

  local activeTarget = EnsureTranslateMemoLang()

  local function ApplyAsyncResult(finalText)
    if not finalText or finalText == "" then return end
    finalText = string_gsub(finalText, "%s+", " ")
    finalText = string_gsub(finalText, "%s+$", "")
    if finalText ~= "" and finalText ~= msgObj.message then
      if activeTarget ~= "en" and not msgObj._catText then
        msgObj._catText = msgObj.message
      end
      if activeTarget == "en" then
        SetTranslateMemo(raw, finalText)
      end
      msgObj.message = finalText
      msgObj._catCache = nil
      msgObj._cleanLower = nil
      msgObj._wtUpgraded = true
      if DBB2 and DBB2.perf then
        DBB2.perf.wtAsyncUpgrades = DBB2.perf.wtAsyncUpgrades + 1
      end
      if DBB2 and DBB2.Trace then
        DBB2:Trace("TRANSLATE", "async DLL upgrade: " .. string_sub(finalText, 1, 60))
      end
      if DBB2.api.ScheduleGUIRefresh then
        DBB2.api.ScheduleGUIRefresh()
      end
    end
  end

  -- Hub v3 single-pass fast-path: let Hub decide dedup_attached (0 DLL slots) before queue limits.
  -- Only mark _wtRequested = true when actually resolved, queued, or attached.
  if type(WoWTranslate_ResolveOrQueue) == "function" then
    local syncText, status = WoWTranslate_ResolveOrQueue(raw, function(finalText)
      ApplyAsyncResult(finalText)
    end, "LOW")
    if syncText then
      msgObj._wtRequested = true
      ApplyAsyncResult(syncText)
      return true
    end
    if status == "queued" or status == "dedup_attached" then
      msgObj._wtRequested = true
      return true
    end
    return false
  end

  -- Hub v2 / Legacy fallbacks respect pending count cap
  if type(WoWTranslate_API.GetPendingCount) == "function" and WoWTranslate_API.GetPendingCount() >= 3 then
    return false
  end
  msgObj._wtRequested = true

  if type(WoWTranslate_TranslateExternal) == "function" then
    return WoWTranslate_TranslateExternal(raw, function(finalText)
      ApplyAsyncResult(finalText)
    end, "LOW")
  end

  -- Legacy fallback for older WoWTranslate versions
  local segments = SegmentLinks(raw)
  local parts = {}
  local linkIndex = 0
  for _, seg in ipairs(segments) do
    if seg.type == "link" then
      linkIndex = linkIndex + 1
      table_insert(parts, " http://ph.wt/" .. linkIndex .. " ")
    else
      local clean = string_gsub(seg.content, "|c%x%x%x%x%x%x%x%x", "")
      clean = string_gsub(clean, "|r", "")
      table_insert(parts, clean)
    end
  end
  local plainText = table_concat(parts)
  if plainText == "" then return false end

  return WoWTranslate_API.Translate(plainText, function(translation)
    if not translation or translation == "" then return end
    if type(WoWTranslate_CacheSave) == "function" then
      WoWTranslate_CacheSave(raw, translation)
    end
    ApplyAsyncResult(ReconstructWithLinks(segments, translation))
  end, "zh", "LOW")
end

-- Subscribe to WoWTranslate Hub ON_TRANSLATED push events (O(1) message lookup + debounced UI)
local wtSubFrame = CreateFrame("Frame")
wtSubFrame:RegisterEvent("PLAYER_LOGIN")
wtSubFrame:SetScript("OnEvent", function()
  if type(WoWTranslate_RegisterCallback) ~= "function" then return end
  WoWTranslate_RegisterCallback("ON_TRANSLATED", function(rawText, translated, targetLang)
    if not rawText or rawText == "" or not translated or translated == "" then return end
    local activeTarget = (WoWTranslateDB and WoWTranslateDB.incomingToLang) or "en"
    if targetLang and targetLang ~= activeTarget then return end

    -- O(1) fast-skip: ignore chat translations that DBB2 never stored
    local targetBucket = DBB2 and DBB2._messagesByRaw and DBB2._messagesByRaw[rawText]
    if not targetBucket then return end
    local bucketCount = table_getn(targetBucket)
    if bucketCount == 0 then return end

    local upgraded
    if type(WoWTranslate_ReconstructMessage) == "function" then
      upgraded = WoWTranslate_ReconstructMessage(rawText, translated)
    else
      upgraded = ReconstructWithLinks(SegmentLinks(rawText), translated)
    end
    upgraded = string_gsub(upgraded, "%s+", " ")
    upgraded = string_gsub(upgraded, "%s+$", "")
    if upgraded == "" then return end

    if activeTarget == "en" then
      SetTranslateMemo(rawText, upgraded)
    end

    local anyChanged = false
    for i = 1, bucketCount do
      local targetMsg = targetBucket[i]
      if targetMsg and targetMsg.message ~= upgraded then
        if activeTarget ~= "en" and not targetMsg._catText then
          targetMsg._catText = targetMsg.message
        end
        targetMsg.message = upgraded
        targetMsg._catCache = nil
        targetMsg._cleanLower = nil
        targetMsg._wtUpgraded = true
        anyChanged = true
      end
    end
    if anyChanged then
      if DBB2.perf then
        DBB2.perf.wtAsyncUpgrades = (DBB2.perf.wtAsyncUpgrades or 0) + 1
      end
      if DBB2.api.ScheduleGUIRefresh then
        DBB2.api.ScheduleGUIRefresh()
      end
    end
  end)
end)
