-- DBB2 Categories API
-- Core category management functions for message filtering
--
-- NOTE: Default category data and initialization is in modules/categories.lua
-- This file provides the API functions that operate on category data.
--
-- Includes:
-- - Category collapse state (UI)
-- - Category management (get, update, select)
-- - Tag parsing utilities
-- - Filter tags (AND-condition filtering for groups/professions)
-- - Level range filtering (dungeon/raid level appropriateness)
-- - Message matching and categorization
--
-- Related files:
-- - env/tag_exclusions.lua: Tag false positive exclusion rules (DBB2.env.IsTagExcluded)

-- Localize frequently used globals for performance
local string_lower = string.lower
local string_find = string.find
local string_sub = string.sub
local string_len = string.len
local string_byte = string.byte
local string_gfind = string.gfind
local string_gsub = string.gsub
local table_insert = table.insert
local table_concat = table.concat
local table_getn = table.getn
local ipairs = ipairs
local pairs = pairs
local math_abs = math.abs

local function IsAsciiAlnumByte(b)
  return b and ((b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122))
end

local function IsAsciiDigitByte(b)
  return b and (b >= 48 and b <= 57)
end

-- =====================================================
-- CATEGORY COLLAPSE STATE API
-- =====================================================
-- Functions for managing the collapsed/expanded state of categories in the UI.
-- Collapsed categories show only the header, hiding their messages.

-- [ IsCategoryCollapsed ]
-- Checks whether a category is currently collapsed in the UI.
-- Collapsed categories show only the header row, hiding their messages.
--
-- @param categoryType  [string]  Category type: "groups", "professions", or "hardcore"
-- @param categoryName  [string]  The display name of the category
-- @return              [boolean] true if collapsed, false if expanded or not found
function DBB2.api.IsCategoryCollapsed(categoryType, categoryName)
  if not categoryType or not categoryName then return false end
  if not DBB2_Config.categoryCollapsed then return false end
  if not DBB2_Config.categoryCollapsed[categoryType] then return false end
  return DBB2_Config.categoryCollapsed[categoryType][categoryName] or false
end

-- [ SetCategoryCollapsed ]
-- Sets the collapsed/expanded state of a category in the UI.
-- Creates the necessary config tables if they don't exist.
--
-- @param categoryType  [string]  Category type: "groups", "professions", or "hardcore"
-- @param categoryName  [string]  The display name of the category
-- @param collapsed     [boolean] true to collapse, false to expand
-- @return              [boolean] true if set successfully, false if invalid params
function DBB2.api.SetCategoryCollapsed(categoryType, categoryName, collapsed)
  if not categoryType or not categoryName then return false end
  if not DBB2_Config.categoryCollapsed then
    DBB2_Config.categoryCollapsed = {}
  end
  if not DBB2_Config.categoryCollapsed[categoryType] then
    DBB2_Config.categoryCollapsed[categoryType] = {}
  end
  DBB2_Config.categoryCollapsed[categoryType][categoryName] = collapsed
  return true
end

-- [ ToggleCategoryCollapsed ]
-- Toggles the collapsed/expanded state of a category.
-- If collapsed, expands it; if expanded, collapses it.
--
-- @param categoryType  [string]  Category type: "groups", "professions", or "hardcore"
-- @param categoryName  [string]  The display name of the category
-- @return              [boolean] The new collapsed state (true = now collapsed)
function DBB2.api.ToggleCategoryCollapsed(categoryType, categoryName)
  local isCollapsed = DBB2.api.IsCategoryCollapsed(categoryType, categoryName)
  DBB2.api.SetCategoryCollapsed(categoryType, categoryName, not isCollapsed)
  return not isCollapsed
end

-- =====================================================
-- CATEGORY MANAGEMENT API
-- =====================================================
-- Functions for retrieving and modifying category definitions.
-- Categories contain tags used to match messages to dungeon/raid groups,
-- profession services, or hardcore-specific content.

-- [ GetCategories ]
-- Returns all categories for a given type from the saved config.
--
-- @param categoryType  [string] Category type: "groups", "professions", or "hardcore"
-- @return              [table]  Array of category objects, or empty table if not found
--                               Each category: { name, selected, tags, _tagsLower, _tagsLen }
function DBB2.api.GetCategories(categoryType)
  if not categoryType then return {} end
  if not DBB2_Config.categories then return {} end
  return DBB2_Config.categories[categoryType] or {}
end

-- [ GetCategoryByName ]
-- Finds and returns a specific category by its display name.
--
-- @param categoryType  [string]  Category type: "groups", "professions", or "hardcore"
-- @param name          [string]  The exact display name of the category
-- @return              [table]   The category object if found, or nil
-- @return              [number]  The index in the categories array, or nil
function DBB2.api.GetCategoryByName(categoryType, name)
  if not categoryType or not name then return nil end
  local cats = DBB2.api.GetCategories(categoryType)
  for i, cat in ipairs(cats) do
    if cat.name == name then
      return cat, i
    end
  end
  return nil
end


-- [ UpdateCategoryTags ]
-- Updates the search tags for a category.
-- Also pre-computes lowercase versions and lengths for faster matching.
--
-- @param categoryType  [string]  Category type: "groups", "professions", or "hardcore"
-- @param categoryName  [string]  The display name of the category to update
-- @param newTags       [table]   Array of tag strings (e.g., {"mc", "molten core", "molten"})
-- @return              [boolean] true if updated successfully, false if category not found
function DBB2.api.InvalidateCategoryCache()
  DBB2._catConfigRev = (DBB2._catConfigRev or 1) + 1
end

function DBB2.api.UpdateCategoryTags(categoryType, categoryName, newTags)
  local cat = DBB2.api.GetCategoryByName(categoryType, categoryName)
  if cat then
    cat.tags = newTags or {}
    -- Pre-compute lowercase tags, lengths, and wildcard flags for faster matching
    cat._tagsLower = {}
    cat._tagsLen = {}
    cat._tagsIsWildcard = {}
    cat._nameLower = string_lower(cat.name or "")
    local count = table_getn(cat.tags)
    for i = 1, count do
      local lower = string_lower(cat.tags[i])
      cat._tagsLower[i] = lower
      cat._tagsLen[i] = string_len(lower)
      cat._tagsIsWildcard[i] = string_find(lower, "[%*%?%[%]%{%}\\]") ~= nil
    end
    cat._tagsCount = count
    DBB2.api.InvalidateCategoryCache()
    return true
  end
  return false
end

-- [ EnsureTagsPrecomputed ]
-- Ensures a category has pre-computed lowercase tags
-- Called internally before matching
local function EnsureTagsPrecomputed(category)
  if not category._nameLower then
    category._nameLower = string_lower(category.name or "")
  end
  local tags = category.tags
  local tagsCount = tags and table_getn(tags) or 0
  if category._tagsLower and category._tagsCount == tagsCount and category._tagsIsWildcard then
    return
  end

  local tagsLower = {}
  local tagsLen = {}
  local tagsIsWildcard = {}
  for i = 1, tagsCount do
    local lower = string_lower(tags[i])
    tagsLower[i] = lower
    tagsLen[i] = string_len(lower)
    tagsIsWildcard[i] = string_find(lower, "[%*%?%[%]%{%}\\]") ~= nil
  end
  category._tagsLower = tagsLower
  category._tagsLen = tagsLen
  category._tagsIsWildcard = tagsIsWildcard
  category._tagsCount = tagsCount
end

-- [ SetCategorySelected ]
-- Enables or disables a category for message matching.
-- Disabled categories will not match any messages (unless ignoreSelected is used).
--
-- @param categoryType  [string]  Category type: "groups", "professions", or "hardcore"
-- @param categoryName  [string]  The display name of the category
-- @param selected      [boolean] true to enable, false to disable
-- @return              [boolean] true if updated successfully, false if category not found
function DBB2.api.SetCategorySelected(categoryType, categoryName, selected)
  local cat = DBB2.api.GetCategoryByName(categoryType, categoryName)
  if cat then
    cat.selected = selected and true or false
    DBB2.api.InvalidateCategoryCache()
    return true
  end
  return false
end

-- =====================================================
-- TAG PARSING UTILITIES
-- =====================================================
-- Functions for converting between tag string formats.

-- [ ParseTagsString ]
-- Converts a comma-separated string into an array of tags.
-- Trims whitespace and converts to lowercase.
--
-- Example: "MC, BWL, Ony" -> {"mc", "bwl", "ony"}
--
-- @param str     [string] Comma-separated tags string
-- @return        [table]  Array of lowercase tag strings
function DBB2.api.ParseTagsString(str)
  local tags = {}
  if not str or str == "" then return tags end
  
  for tag in string_gfind(str, "([^,]+)") do
    -- Trim whitespace
    tag = string_gsub(tag, "^%s*(.-)%s*$", "%1")
    tag = string_lower(tag)
    if tag ~= "" then
      table_insert(tags, tag)
    end
  end
  return tags
end

-- [ TagsToString ]
-- Converts an array of tags into a comma-separated string.
-- Uses table.concat for efficiency.
--
-- Example: {"mc", "bwl", "ony"} -> "mc, bwl, ony"
--
-- @param tags    [table]  Array of tag strings
-- @return        [string] Comma-separated string, or empty string if no tags
function DBB2.api.TagsToString(tags)
  if not tags then return "" end
  if table_getn(tags) == 0 then return "" end
  
  -- table.concat is more efficient than manual concatenation
  return table_concat(tags, ", ")
end


-- =====================================================
-- FILTER TAGS API
-- =====================================================
-- Filter tags are additional tags that must ALSO match (AND condition)
-- when enabled, allowing filtering for specific message types like LFG/LFM
-- for groups or LFW/WTB/WTS for professions.

-- [ GetFilterTags ]
-- Returns the filter tags configuration for a category type.
-- Filter tags are additional tags that must ALSO match (AND condition)
-- when enabled, allowing filtering for specific message types.
--
-- @param categoryType  [string] Category type: "groups" or "professions"
-- @return              [table]  Config table { enabled = boolean, tags = {string...} }, or nil if not found
function DBB2.api.GetFilterTags(categoryType)
  if not categoryType then return nil end
  if not DBB2_Config.filterTags then return nil end
  return DBB2_Config.filterTags[categoryType]
end

-- [ IsFilterTagsEnabled ]
-- Checks whether filter tags are currently enabled for a category type.
-- When enabled, messages must match both category tags AND filter tags.
--
-- @param categoryType  [string]  Category type: "groups" or "professions"
-- @return              [boolean] true if filter tags are enabled, false otherwise
function DBB2.api.IsFilterTagsEnabled(categoryType)
  local filter = DBB2.api.GetFilterTags(categoryType)
  if not filter then return false end
  return filter.enabled or false
end

-- [ SetFilterTagsEnabled ]
-- Enables or disables filter tags for a category type.
-- Creates the necessary config tables if they don't exist.
--
-- @param categoryType  [string]  Category type: "groups" or "professions"
-- @param enabled       [boolean] true to enable filter tags, false to disable
-- @return              [boolean] true if set successfully, false if invalid params
function DBB2.api.SetFilterTagsEnabled(categoryType, enabled)
  if not categoryType then return false end
  if not DBB2_Config.filterTags then
    DBB2_Config.filterTags = {}
  end
  if not DBB2_Config.filterTags[categoryType] then
    DBB2_Config.filterTags[categoryType] = { enabled = false, tags = {} }
  end
  DBB2_Config.filterTags[categoryType].enabled = enabled and true or false
  DBB2.api.InvalidateCategoryCache()
  return true
end

-- [ UpdateFilterTags ]
-- Updates the filter tags array for a category type.
-- Creates the necessary config tables if they don't exist.
--
-- @param categoryType  [string] Category type: "groups" or "professions"
-- @param newTags       [table]  Array of tag strings (e.g., {"lfg", "lfm", "lf1m"})
-- @return              [boolean] true if updated successfully, false if invalid params
function DBB2.api.UpdateFilterTags(categoryType, newTags)
  if not categoryType then return false end
  if not DBB2_Config.filterTags then
    DBB2_Config.filterTags = {}
  end
  if not DBB2_Config.filterTags[categoryType] then
    DBB2_Config.filterTags[categoryType] = { enabled = false, tags = {} }
  end
  DBB2_Config.filterTags[categoryType].tags = newTags or {}
  DBB2.api.InvalidateCategoryCache()
  return true
end

-- [ MatchFilterTags ]
-- Checks if a message matches any of the filter tags for a category type.
-- Uses word boundary matching for plain tags and wildcard matching for patterns.
-- Returns true if filter is disabled (pass-through behavior).
--
-- Supports wildcard patterns: * (any chars), ? (one char), [abc], [a-z], {a,b,c}
-- Also matches tags followed by digits (e.g., "lf1m", "lf2m" for "lf" tag).
--
-- @param message       [string]  The message text to check
-- @param categoryType  [string]  Category type: "groups" or "professions"
-- @return              [boolean] true if matches any filter tag, or if filter is disabled
function DBB2.api.MatchFilterTags(message, categoryType)
  -- If filter is disabled, always return true (no filtering)
  if not DBB2.api.IsFilterTagsEnabled(categoryType) then
    return true
  end
  
  local filter = DBB2.api.GetFilterTags(categoryType)
  if not filter or not filter.tags then
    return true  -- No tags defined, pass through
  end
  
  -- Quick check: any tags at all?
  local hasAnyTags = false
  for _ in ipairs(filter.tags) do
    hasAnyTags = true
    break
  end
  if not hasAnyTags then
    return true  -- No tags, pass through
  end
  
  local lowerMsg = string_lower(message or "")
  if lowerMsg == "" then return false end
  
  local msgLen = string_len(lowerMsg)
  
  for _, tag in ipairs(filter.tags) do
    local lowerTag = string_lower(tag)
    local tagLen = string_len(lowerTag)
    
    -- Check if tag contains wildcard special characters
    local isWildcard = string_find(lowerTag, "[%*%?%[%]%{%}\\]")
    
    if isWildcard then
      -- Use wildcard matching
      if DBB2.api.MatchWildcard(lowerMsg, lowerTag) then
        return true
      end
    else
      -- Plain text matching with word boundaries
      local startPos = 1
      while true do
        local foundPos = string_find(lowerMsg, lowerTag, startPos, true)
        if not foundPos then
          break
        end
        
        -- Check word boundaries
        local charBefore = ""
        if foundPos > 1 then
          charBefore = string_sub(lowerMsg, foundPos - 1, foundPos - 1)
        end
        
        local afterPos = foundPos + tagLen
        local charAfter = ""
        if afterPos <= msgLen then
          charAfter = string_sub(lowerMsg, afterPos, afterPos)
        end
        
        local validBefore = (foundPos == 1) or not string_find(charBefore, "[%w]")
        local validAfter = (afterPos > msgLen) or not string_find(charAfter, "[%w]")
        
        -- Also allow digits after (like LF1M, LF2M)
        if not validAfter and string_find(charAfter, "%d") then
          local digitEndPos = afterPos
          while digitEndPos <= msgLen and string_find(string_sub(lowerMsg, digitEndPos, digitEndPos), "%d") do
            digitEndPos = digitEndPos + 1
          end
          -- Check for 'M' after digits (for patterns like LF1M, LF2M)
          if digitEndPos <= msgLen then
            local afterDigits = string_sub(lowerMsg, digitEndPos, digitEndPos)
            if string_lower(afterDigits) == "m" then
              digitEndPos = digitEndPos + 1
            end
          end
          -- Check boundary after digits/M
          if digitEndPos > msgLen or not string_find(string_sub(lowerMsg, digitEndPos, digitEndPos), "[%w]") then
            validAfter = true
          end
        end
        
        if validBefore and validAfter then
          return true
        end
        
        startPos = foundPos + 1
      end
    end
  end
  
  return false
end

-- =====================================================
-- LEVEL RANGE API
-- =====================================================
-- Functions for level-based category filtering.
-- Level ranges define the appropriate player level for dungeon/raid content.
-- Level ranges are populated by modules/categories.lua during initialization
-- and stored in DBB2.categoryLevelRanges lookup table.

-- [ GetCategoryLevelRange ]
-- Returns the level range for a category (used for level filtering).
-- Level ranges define the appropriate player level for dungeon/raid content.
--
-- @param categoryName  [string] The display name of the category
-- @return              [table]  Level range table { minLevel = number, maxLevel = number }, or nil if not found
function DBB2.api.GetCategoryLevelRange(categoryName)
  if DBB2.categoryLevelRanges and DBB2.categoryLevelRanges[categoryName] then
    return DBB2.categoryLevelRanges[categoryName]
  end
  return nil
end

-- [ GetCategoryLevelRangeText ]
-- Returns a compact display string for a category level range.
-- Used by the Groups tab to show subtle recommended level info.
--
-- @param categoryName  [string] The display name of the category
-- @return              [string] Compact range string (e.g. "[16-24]" or "[60]"), or nil if not found/hidden
function DBB2.api.GetCategoryLevelRangeText(categoryName)
  if not categoryName or categoryName == "Custom Category" then
    return nil
  end

  local levelRange = DBB2.api.GetCategoryLevelRange(categoryName)
  if not levelRange then
    return nil
  end

  if levelRange.minLevel == levelRange.maxLevel then
    return "[" .. levelRange.minLevel .. "]"
  end

  return "[" .. levelRange.minLevel .. "-" .. levelRange.maxLevel .. "]"
end

-- [ IsLevelAppropriate ]
-- Checks if a category is appropriate for the given player level.
-- Used to filter out content that is too high or too low level.
-- Categories without defined level ranges are considered appropriate for all levels.
--
-- @param categoryName  [string] The display name of the category
-- @param playerLevel   [number] Player's level (optional, defaults to UnitLevel("player"))
-- @return              [boolean] true if player level is within category's range, or if no range defined
function DBB2.api.IsLevelAppropriate(categoryName, playerLevel)
  playerLevel = playerLevel or UnitLevel("player")
  local levelRange = DBB2.api.GetCategoryLevelRange(categoryName)
  if levelRange then
    return playerLevel >= levelRange.minLevel and playerLevel <= levelRange.maxLevel
  end
  -- If no level range defined, assume it's appropriate for all levels
  return true
end

-- =====================================================
-- MESSAGE MATCHING API
-- =====================================================
-- Functions for matching messages to categories based on tags.

-- [ MatchMessageToCategory ]
-- Checks if a message matches any tag in a category.
-- Uses word boundary matching to avoid partial matches (e.g., "dm" won't match "admin").
--
-- Features:
-- - Supports wildcard patterns: * (any chars), ? (one char), [abc], [a-z], [!abc], {a,b,c}
-- - Matches tags followed by 1-2 digits or "x" + digits (e.g., "zg15", "ony12", "bmx2")
-- - Special handling for "aq" tag to distinguish Temple (40) from Ruins (20)
-- - Special handling for "kara" tag to distinguish Upper (40) from Lower (10)
-- - Applies tag exclusion rules to prevent false positives (e.g., "ST" for server time)
-- - If filter tags are enabled, message must match BOTH category tags AND filter tags
--
-- @param message        [string]  The message text to check
-- @param category       [table]   Category object with .selected, .tags, ._tagsLower, ._tagsLen
-- @param ignoreSelected [boolean] If true, skip the .selected check (for mode 2 filtering)
-- @param categoryType   [string]  Optional: "groups", "professions", or "hardcore" for filter tag checking
-- @param ignoreFilterTags [boolean] Optional: if true, skip the extra filter tag gate
-- @return               [boolean] true if message matches the category
function DBB2.api.MatchMessageToCategory(message, category, ignoreSelected, categoryType, ignoreFilterTags, preLowerMsg, skipFilterTagCheck)
  if not category then
    return false
  end
  if not ignoreSelected and not category.selected then
    return false
  end
  if not category.tags or not category.tags[1] then
    return false
  end
  
  local lowerMsg = preLowerMsg or string_lower(message or "")
  if lowerMsg == "" then return false end
  
  -- Check filter tags first (if enabled for this category type)
  -- This is an AND condition - message must match BOTH filter tags AND category tags
  if not skipFilterTagCheck and not ignoreFilterTags and categoryType and (categoryType == "groups" or categoryType == "professions" or categoryType == "hardcore") then
    if not DBB2.api.MatchFilterTags(message, categoryType) then
      return false
    end
  end
  
  -- Ensure pre-computed lowercase tags exist
  EnsureTagsPrecomputed(category)
  
  local msgLen = string_len(lowerMsg)
  local tagsLower = category._tagsLower
  local tagsLen = category._tagsLen
  local tagsIsWildcard = category._tagsIsWildcard
  local tagsCount = category._tagsCount or 0
  local wcMatch = DBB2.api.wildcards and DBB2.api.wildcards.Match
  
  for i = 1, tagsCount do
    local lowerTag = tagsLower[i]
    local tagLen = tagsLen[i]

    if tagsIsWildcard[i] then
      -- Use wildcard matching for patterns (lowerMsg & lowerTag already lowercased)
      if wcMatch and wcMatch(lowerMsg, lowerTag, false) then
        return true
      end
    else
      -- Plain text matching with word boundaries (byte-level checks, zero 1-char string allocs)
      local startPos = 1

      while true do
        local foundPos = string_find(lowerMsg, lowerTag, startPos, true)
        if not foundPos then
          break
        end

        local validBefore = (foundPos == 1) or not IsAsciiAlnumByte(string_byte(lowerMsg, foundPos - 1))

        local afterPos = foundPos + tagLen
        local validAfter = false
        if afterPos > msgLen then
          validAfter = true
        else
          local bAfter = string_byte(lowerMsg, afterPos)
          if not IsAsciiAlnumByte(bAfter) then
            validAfter = true
          elseif IsAsciiDigitByte(bAfter) then
            -- Digit after tag - check for raid group size pattern (1-2 digits)
            local digitEndPos = afterPos + 1
            if digitEndPos <= msgLen and IsAsciiDigitByte(string_byte(lowerMsg, digitEndPos)) then
              digitEndPos = digitEndPos + 1
            end
            local digitsFollowedByBoundary = (digitEndPos > msgLen) or not IsAsciiAlnumByte(string_byte(lowerMsg, digitEndPos))

            if digitsFollowedByBoundary then
              if lowerTag == "aq" then
                local digitSuffix = string_sub(lowerMsg, afterPos, digitEndPos - 1)
                local catNameLower = category._nameLower or string_lower(category.name or "")
                if string_find(catNameLower, "temple", 1, true) or string_find(catNameLower, "aq40", 1, true) then
                  if digitSuffix == "40" then validAfter = true end
                elseif string_find(catNameLower, "ruins", 1, true) or string_find(catNameLower, "aq20", 1, true) then
                  if digitSuffix ~= "40" then validAfter = true end
                end
              elseif lowerTag == "kara" then
                local digitSuffix = string_sub(lowerMsg, afterPos, digitEndPos - 1)
                local catNameLower = category._nameLower or string_lower(category.name or "")
                if string_find(catNameLower, "upper", 1, true) or string_find(catNameLower, "ukh", 1, true) then
                  if digitSuffix == "40" then validAfter = true end
                elseif string_find(catNameLower, "lower", 1, true) or string_find(catNameLower, "lkh", 1, true) then
                  if digitSuffix ~= "40" then validAfter = true end
                end
              else
                validAfter = true
              end
            end
          elseif bAfter == 120 then -- 'x' shorthand like "bmx2" or "mcx3"
            local digitPos = afterPos + 1
            if digitPos <= msgLen and IsAsciiDigitByte(string_byte(lowerMsg, digitPos)) then
              digitPos = digitPos + 1
              if digitPos <= msgLen and IsAsciiDigitByte(string_byte(lowerMsg, digitPos)) then
                digitPos = digitPos + 1
              end
              if digitPos > msgLen or not IsAsciiAlnumByte(string_byte(lowerMsg, digitPos)) then
                validAfter = true
              end
            end
          end
        end

        if validBefore and validAfter then
          if not DBB2.env.IsTagExcluded(lowerTag, lowerMsg, foundPos, tagLen, category) then
            return true
          end
        end

        startPos = foundPos + 1
      end
    end
  end
  return false
end


-- [ CategorizeMessage ]
-- Determines which categories a message belongs to across all category types.
-- Checks groups, professions, and hardcore categories.
--
-- @param message          [string]  The message text to categorize
-- @param ignoreSelected   [boolean] If true, match against all categories regardless of enabled state
-- @param ignoreFilterTags [boolean] If true, skip group/profession filter tag checks
-- @return               [table]   Result table with structure:
--                                 {
--                                   groups = {string...},      -- Array of matched group category names
--                                   professions = {string...}, -- Array of matched profession category names
--                                   hardcore = {string...},    -- Array of matched hardcore category names
--                                   isHardcore = boolean       -- true if any hardcore category matched
--                                 }
local _catStringMemo = {}
local _catStringMemoRev = 0
local _catStringMemoCount = 0
local CAT_MEMO_MAX = 128

-- O(textLen) first-byte prefix bucket prefilter across all 56 categories (~208 tags).
-- Rebuilt automatically whenever DBB2._catConfigRev changes.
local _tagBucketIndex = nil
local _tagBucketIndexRev = -1

local function BuildTagBucketIndex(rev)
  local buckets = {}
  local wildcardCats = { groups = {}, professions = {}, hardcore = {} }
  local catTypes = { "groups", "professions", "hardcore" }

  for ti = 1, 3 do
    local ctype = catTypes[ti]
    local catList = DBB2_Config.categories[ctype]
    if catList then
      for ci = 1, table_getn(catList) do
        local cat = catList[ci]
        if cat and cat.tags and cat.tags[1] then
          EnsureTagsPrecomputed(cat)
          local hasWildcard = false
          for i = 1, cat._tagsCount do
            if cat._tagsIsWildcard[i] then
              hasWildcard = true
            else
              local lowerTag = cat._tagsLower[i]
              local tlen = cat._tagsLen[i]
              if tlen > 0 then
                local b1 = string_byte(lowerTag, 1)
                local bucket = buckets[b1]
                if not bucket then
                  bucket = { minLen = tlen, n = 0 }
                  buckets[b1] = bucket
                elseif tlen < bucket.minLen then
                  bucket.minLen = tlen
                end
                local n = bucket.n + 1
                bucket.n = n
                bucket[n] = {
                  tag      = lowerTag,
                  tagLen   = tlen,
                  nextByte = (tlen > 1) and string_byte(lowerTag, 2) or nil,
                  lastByte = string_byte(lowerTag, tlen),
                  cat      = cat,
                }
              end
            end
          end
          cat._hasWildcard = hasWildcard
          if hasWildcard then
            table_insert(wildcardCats[ctype], cat)
          end
        end
      end
    end
  end

  _tagBucketIndex = { buckets = buckets, wildcardCats = wildcardCats }
  _tagBucketIndexRev = rev
  return _tagBucketIndex
end

-- Fast O(textLen) word-start scan returning a set of candidate categories whose plain tag
-- appears in lowerMsg at a valid left word boundary.
local function FindCandidateCategories(lowerMsg, idx)
  local buckets = idx.buckets
  local msgLen = string_len(lowerMsg)
  local candSet = nil
  local prevAlnum = false

  for pos = 1, msgLen do
    local b1 = string_byte(lowerMsg, pos)
    if not prevAlnum then
      local bucket = buckets[b1]
      local remLen = msgLen - pos + 1
      if bucket and remLen >= bucket.minLen then
        local nextB = (remLen > 1) and string_byte(lowerMsg, pos + 1) or nil
        for i = 1, bucket.n do
          local e = bucket[i]
          local endPos = pos + e.tagLen - 1
          if endPos <= msgLen and (not e.nextByte or nextB == e.nextByte) and string_byte(lowerMsg, endPos) == e.lastByte then
            if e.tagLen == 1 or string_sub(lowerMsg, pos, endPos) == e.tag then
              if not candSet then candSet = {} end
              candSet[e.cat] = true
            end
          end
        end
      end
    end
    prevAlnum = IsAsciiAlnumByte(b1)
  end
  return candSet
end

function DBB2.api.CategorizeMessage(message, ignoreSelected, ignoreFilterTags)
  if not message or message == "" or not DBB2_Config.categories then
    return { groups = {}, professions = {}, hardcore = {}, isHardcore = false }
  end

  local rev = DBB2._catConfigRev or 1
  if _catStringMemoRev ~= rev then
    _catStringMemo = {}
    _catStringMemoRev = rev
    _catStringMemoCount = 0
  end
  local memoKey = (ignoreSelected and "1" or "0") .. ":" .. (ignoreFilterTags and "1" or "0") .. "|" .. message
  local cached = _catStringMemo[memoKey]
  if cached then
    return cached
  end

  local result = {
    groups = {},
    professions = {},
    hardcore = {},
    isHardcore = false
  }
  
  local lowerMsg = string_lower(message)
  local idx = (_tagBucketIndexRev == rev and _tagBucketIndex) or BuildTagBucketIndex(rev)
  local candSet = FindCandidateCategories(lowerMsg, idx)
  local wildcardCats = idx.wildcardCats

  -- Check groups
  local groupsPassFilter = ignoreFilterTags or DBB2.api.MatchFilterTags(message, "groups")
  if groupsPassFilter and (candSet or wildcardCats.groups[1]) then
    local cats = DBB2_Config.categories.groups or {}
    for ci = 1, table_getn(cats) do
      local cat = cats[ci]
      if (candSet and candSet[cat]) or cat._hasWildcard then
        if DBB2.api.MatchMessageToCategory(message, cat, ignoreSelected, "groups", ignoreFilterTags, lowerMsg, true) then
          table_insert(result.groups, cat.name)
        end
      end
    end
  end
  
  -- Check professions
  local profPassFilter = ignoreFilterTags or DBB2.api.MatchFilterTags(message, "professions")
  if profPassFilter and (candSet or wildcardCats.professions[1]) then
    local cats = DBB2_Config.categories.professions or {}
    for ci = 1, table_getn(cats) do
      local cat = cats[ci]
      if (candSet and candSet[cat]) or cat._hasWildcard then
        if DBB2.api.MatchMessageToCategory(message, cat, ignoreSelected, "professions", ignoreFilterTags, lowerMsg, true) then
          table_insert(result.professions, cat.name)
        end
      end
    end
  end
  
  -- Check hardcore
  if (ignoreFilterTags or DBB2.api.MatchFilterTags(message, "hardcore")) and (candSet or wildcardCats.hardcore[1]) then
    local cats = DBB2_Config.categories.hardcore or {}
    for ci = 1, table_getn(cats) do
      local cat = cats[ci]
      if (candSet and candSet[cat]) or cat._hasWildcard then
        if DBB2.api.MatchMessageToCategory(message, cat, ignoreSelected, "hardcore", ignoreFilterTags, lowerMsg, true) then
          table_insert(result.hardcore, cat.name)
          result.isHardcore = true
        end
      end
    end
  end
  
  if _catStringMemoCount >= CAT_MEMO_MAX then
    _catStringMemo = {}
    _catStringMemoCount = 0
  end
  _catStringMemo[memoKey] = result
  _catStringMemoCount = _catStringMemoCount + 1

  return result
end

-- [ GetMessageCategories ]
-- Cached wrapper around CategorizeMessage for stored message objects.
-- Automatically invalidates when DBB2._catConfigRev changes or msg.message changes.
function DBB2.api.GetMessageCategories(msgObj, ignoreSelected, ignoreFilterTags)
  if DBB2.perf then
    DBB2.perf.categorizeCalls = DBB2.perf.categorizeCalls + 1
  end
  if not msgObj or not msgObj.message then
    return DBB2.api.CategorizeMessage(nil, ignoreSelected, ignoreFilterTags)
  end
  local rev = DBB2._catConfigRev or 1
  local modeKey = (ignoreSelected and "1" or "0") .. ":" .. (ignoreFilterTags and "1" or "0")
  local catInput = msgObj._catText or msgObj.message
  if msgObj._catCache and msgObj._catCacheRev == rev and msgObj._catCacheMsg == catInput and msgObj._catCache[modeKey] then
    if DBB2.perf then
      DBB2.perf.categorizeCacheHits = DBB2.perf.categorizeCacheHits + 1
    end
    return msgObj._catCache[modeKey]
  end
  if not msgObj._catCache or msgObj._catCacheRev ~= rev or msgObj._catCacheMsg ~= catInput then
    msgObj._catCache = {}
    msgObj._catCacheRev = rev
    msgObj._catCacheMsg = catInput
  end
  local res = DBB2.api.CategorizeMessage(catInput, ignoreSelected, ignoreFilterTags)
  msgObj._catCache[modeKey] = res
  return res
end

-- [ GetCategorizedMessages ]
-- Returns all messages organized by category for a given type.
-- Only includes messages for selected (enabled) categories.
-- Applies duplicate filtering per category (same sender + message within spam window).
-- Hardcore messages are excluded from groups/professions tabs and vice versa.
--
-- @param categoryType  [string] Category type: "groups", "professions", or "hardcore"
-- @return              [table]  Table mapping category names to message arrays:
--                               { ["Molten Core"] = {msg1, msg2, ...}, ["BWL"] = {...}, ... }
--                               Each message has: sender, message, time, channel, etc.
function DBB2.api.GetCategorizedMessages(categoryType)
  local categorized = {}
  
  if not categoryType then return categorized end
  
  local categories = DBB2.api.GetCategories(categoryType)
  local spamSeconds = DBB2_Config.spamFilterSeconds or 150
  
  -- Initialize empty arrays for each selected category
  for _, cat in ipairs(categories) do
    if cat.selected then
      categorized[cat.name] = {}
    end
  end
  
  -- Guard against nil messages table
  if not DBB2.messages then return categorized end
  
  -- Helper to check if message is duplicate within a category's message list
  local function isDuplicateInCategory(catMessages, msg)
    if spamSeconds <= 0 then return false end
    
    if not msg._cleanLower then
      msg._cleanLower = string_lower(DBB2.api.StripHyperlinks(msg.message or ""))
    end
    local lowerMsg = msg._cleanLower
    local lowerSender = string_lower(msg.sender or "")
    local msgTime = msg.time or 0
    
    for _, existing in ipairs(catMessages) do
      local timeDiff = math_abs(msgTime - (existing.time or 0))
      if timeDiff <= spamSeconds then
        if not existing._cleanLower then
          existing._cleanLower = string_lower(DBB2.api.StripHyperlinks(existing.message or ""))
        end
        local existingMsg = existing._cleanLower
        local existingSender = string_lower(existing.sender or "")
        if existingSender == lowerSender and existingMsg == lowerMsg then
          return true
        end
      end
    end
    return false
  end
  
  -- Categorize each message (using per-message cache)
  for _, msg in ipairs(DBB2.messages) do
    local msgCategories = DBB2.api.GetMessageCategories(msg)
    
    if categoryType == "hardcore" then
      -- Only show hardcore messages in hardcore tab
      for _, catName in ipairs(msgCategories.hardcore) do
        if categorized[catName] then
          if not isDuplicateInCategory(categorized[catName], msg) then
            table_insert(categorized[catName], msg)
          end
        end
      end
    else
      -- Skip hardcore messages in other tabs
      if not msgCategories.isHardcore then
        local matchedCats = msgCategories[categoryType] or {}
        for _, catName in ipairs(matchedCats) do
          if categorized[catName] then
            if not isDuplicateInCategory(categorized[catName], msg) then
              table_insert(categorized[catName], msg)
            end
          end
        end
      end
    end
  end
  
  return categorized
end
