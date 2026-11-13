-- ELF: executables, objects and shared libraries, as defined by the System V
-- generic ABI (https://gabi.xinuos.com). One description covers both classes
-- (32 and 64 bit) and both byte orders: the readers are chosen once the
-- identification bytes are known. Field names are the ones the ABI uses.

local CLASS = { [1] = "ELF32", [2] = "ELF64" }
local DATA = { [1] = "LSB", [2] = "MSB" }
local OSABI = {
  [0] = "SYSV", [1] = "HPUX", [2] = "NETBSD", [3] = "GNU",
  [6] = "SOLARIS", [9] = "FREEBSD", [12] = "OPENBSD",
}
local TYPE = { [0] = "NONE", [1] = "REL", [2] = "EXEC", [3] = "DYN", [4] = "CORE" }
local MACHINE = {
  [3] = "386", [8] = "MIPS", [20] = "PPC", [21] = "PPC64", [22] = "S390",
  [40] = "ARM", [62] = "X86_64", [183] = "AARCH64", [243] = "RISCV", [258] = "LOONGARCH",
}
-- Machines LENTE can disassemble.
local ARCH = { [62] = "x86_64", [183] = "aarch64" }

local PT = {
  [0] = "NULL", [1] = "LOAD", [2] = "DYNAMIC", [3] = "INTERP", [4] = "NOTE",
  [5] = "SHLIB", [6] = "PHDR", [7] = "TLS",
  [0x6474e550] = "GNU_EH_FRAME", [0x6474e551] = "GNU_STACK",
  [0x6474e552] = "GNU_RELRO", [0x6474e553] = "GNU_PROPERTY",
}
local PF = { [0x1] = "X", [0x2] = "W", [0x4] = "R" }
local PT_INTERP = 3

local SHT = {
  [0] = "NULL", [1] = "PROGBITS", [2] = "SYMTAB", [3] = "STRTAB", [4] = "RELA",
  [5] = "HASH", [6] = "DYNAMIC", [7] = "NOTE", [8] = "NOBITS", [9] = "REL",
  [10] = "SHLIB", [11] = "DYNSYM", [14] = "INIT_ARRAY", [15] = "FINI_ARRAY",
  [16] = "PREINIT_ARRAY", [17] = "GROUP", [18] = "SYMTAB_SHNDX",
  [0x6ffffff6] = "GNU_HASH", [0x6ffffffd] = "VERDEF",
  [0x6ffffffe] = "VERNEED", [0x6fffffff] = "VERSYM",
}
local SHF = {
  [0x1] = "WRITE", [0x2] = "ALLOC", [0x4] = "EXECINSTR", [0x10] = "MERGE",
  [0x20] = "STRINGS", [0x40] = "INFO_LINK", [0x80] = "LINK_ORDER",
  [0x200] = "GROUP", [0x400] = "TLS",
}
local SHT_PROGBITS, SHT_SYMTAB, SHT_DYNAMIC, SHT_DYNSYM = 1, 2, 6, 11
local SHF_EXECINSTR = 0x4

local STB = { [0] = "LOCAL", [1] = "GLOBAL", [2] = "WEAK" }
local STT = {
  [0] = "NOTYPE", [1] = "OBJECT", [2] = "FUNC", [3] = "SECTION",
  [4] = "FILE", [5] = "COMMON", [6] = "TLS",
}
local STT_FUNC = 2

local DT = {
  [0] = "NULL", [1] = "NEEDED", [2] = "PLTRELSZ", [3] = "PLTGOT", [4] = "HASH",
  [5] = "STRTAB", [6] = "SYMTAB", [7] = "RELA", [8] = "RELASZ", [9] = "RELAENT",
  [10] = "STRSZ", [11] = "SYMENT", [12] = "INIT", [13] = "FINI", [14] = "SONAME",
  [15] = "RPATH", [16] = "SYMBOLIC", [17] = "REL", [18] = "RELSZ", [19] = "RELENT",
  [20] = "PLTREL", [21] = "DEBUG", [22] = "TEXTREL", [23] = "JMPREL",
  [24] = "BIND_NOW", [25] = "INIT_ARRAY", [26] = "FINI_ARRAY",
  [27] = "INIT_ARRAYSZ", [28] = "FINI_ARRAYSZ", [29] = "RUNPATH", [30] = "FLAGS",
}
-- Dynamic entries whose value is an offset into the dynamic string table.
local DT_IS_STRING = { [1] = true, [14] = true, [15] = true, [29] = true }

-- ".text" becomes "text": names are easier to follow without the dot.
local function clean(name)
  if name == nil or #name == 0 then
    return nil
  end
  if name:byte(1) == 46 then
    name = name:sub(2)
  end
  if #name == 0 then
    return nil
  end
  return name
end

lente.map("elf", { version = "1.0.0", description = "ELF executable, object or shared library" }, function(d)
  -- Readers, chosen once the class and the byte order are known.
  local wide, word_t, addr_t, sword_t
  local half, word, addr

  local header = d:struct("header", function(d)
    local ident = d:struct("e_ident", function(d)
      d:magic("\x7fELF")
      d:enum("class", "u8", CLASS)
      d:enum("data", "u8", DATA)
      d:u8("version")
      d:enum("osabi", "u8", OSABI)
      d:u8("abiversion")
      d:bytes("padding", 7)
    end)
    d:check(CLASS[ident.class] ~= nil, "unknown ELF class " .. ident.class)
    d:check(DATA[ident.data] ~= nil, "unknown ELF data encoding " .. ident.data)

    wide = ident.class == 2
    local order = ident.data == 1 and "le" or "be"
    local half_t = "u16" .. order
    word_t = "u32" .. order
    addr_t = (wide and "u64" or "u32") .. order
    sword_t = (wide and "i64" or "i32") .. order
    half = function(name) return d[half_t](d, name) end
    word = function(name) return d[word_t](d, name) end
    addr = function(name) return d[addr_t](d, name) end

    d:enum("e_type", half_t, TYPE)
    d:enum("e_machine", half_t, MACHINE)
    word("e_version")
    addr("e_entry")
    addr("e_phoff")
    addr("e_shoff")
    word("e_flags")
    half("e_ehsize")
    half("e_phentsize")
    half("e_phnum")
    half("e_shentsize")
    half("e_shnum")
    half("e_shstrndx")
  end)

  -- Program headers: what the loader maps into memory.
  local segments = {}
  if header.e_phoff ~= 0 and header.e_phnum > 0 then
    d:check(header.e_phentsize >= (wide and 56 or 32), "program header entries are too small")
    d:seek(header.e_phoff)
    segments = d:array("program_headers", header.e_phnum, function(d, index)
      d:seek(header.e_phoff + (index - 1) * header.e_phentsize)
      d:enum("p_type", word_t, PT)
      if wide then
        d:flags("p_flags", word_t, PF)
        addr("p_offset")
        addr("p_vaddr")
        addr("p_paddr")
        addr("p_filesz")
        addr("p_memsz")
      else
        addr("p_offset")
        addr("p_vaddr")
        addr("p_paddr")
        addr("p_filesz")
        addr("p_memsz")
        d:flags("p_flags", word_t, PF)
      end
      addr("p_align")
    end)
  end

  for _, segment in ipairs(segments) do
    if segment.p_type == PT_INTERP and segment.p_filesz > 0 then
      d:seek(segment.p_offset)
      d:cstring("interpreter", segment.p_filesz)
    end
  end

  -- Section headers: what linkers and tools see.
  local sections = {}
  if header.e_shoff ~= 0 and header.e_shnum > 0 then
    local entry = header.e_shentsize
    d:check(entry >= (wide and 64 or 40), "section header entries are too small")

    -- The table of section names is itself a section; its header says where.
    local names_offset, names_size
    if header.e_shstrndx ~= 0 and header.e_shstrndx < header.e_shnum then
      local at = header.e_shoff + header.e_shstrndx * entry
      names_offset = d:peek(addr_t, at + (wide and 0x18 or 0x10))
      names_size = d:peek(addr_t, at + (wide and 0x20 or 0x14))
    end

    d:seek(header.e_shoff)
    sections = d:array("section_headers", header.e_shnum, function(d, index)
      d:seek(header.e_shoff + (index - 1) * entry)
      local name_index = word("sh_name")
      d:enum("sh_type", word_t, SHT)
      d:flags("sh_flags", addr_t, SHF)
      addr("sh_addr")
      addr("sh_offset")
      addr("sh_size")
      word("sh_link")
      word("sh_info")
      addr("sh_addralign")
      addr("sh_entsize")
      if names_offset ~= nil and math.ult(name_index, names_size) then
        d:at(names_offset + name_index, function()
          d:cstring("name", names_size - name_index)
        end)
      end
    end)
  end

  -- Symbol tables. Functions are remembered so they can be offered as code.
  local functions, seen = {}, {}
  local has_symbols = false
  for _, section in ipairs(sections) do
    if (section.sh_type == SHT_SYMTAB or section.sh_type == SHT_DYNSYM) and section.sh_entsize > 0 then
      has_symbols = true
    end
  end

  if has_symbols then
    d:struct("symbols", function(d)
      for position, section in ipairs(sections) do
        if (section.sh_type == SHT_SYMTAB or section.sh_type == SHT_DYNSYM) and section.sh_entsize > 0 then
          local strings = sections[section.sh_link + 1]
          d:seek(section.sh_offset)
          d:array(clean(section.name) or ("section_" .. (position - 1)), section.sh_size // section.sh_entsize, function(d, index)
            d:seek(section.sh_offset + (index - 1) * section.sh_entsize)
            local name_index = word("st_name")
            local info, value, size, home
            if wide then
              info = d:u8("st_info")
              d:label((STB[info >> 4] or "?") .. " " .. (STT[info & 0xf] or "?"))
              d:u8("st_other")
              home = half("st_shndx")
              value = addr("st_value")
              size = addr("st_size")
            else
              value = addr("st_value")
              size = addr("st_size")
              info = d:u8("st_info")
              d:label((STB[info >> 4] or "?") .. " " .. (STT[info & 0xf] or "?"))
              d:u8("st_other")
              home = half("st_shndx")
            end

            local name
            if strings ~= nil and name_index ~= 0 and math.ult(name_index, strings.sh_size) then
              name = d:at(strings.sh_offset + name_index, function()
                return d:cstring("name", strings.sh_size - name_index)
              end)
            end

            if name ~= nil and #name > 0 and info & 0xf == STT_FUNC and size > 0 then
              local key = name .. "@" .. value
              if not seen[key] then
                seen[key] = true
                functions[#functions + 1] = { name = name, value = value, size = size, home = home }
              end
            end
          end)
        end
      end
    end)
  end

  -- The dynamic section: libraries needed, run paths, tables of the loader.
  for _, section in ipairs(sections) do
    if section.sh_type == SHT_DYNAMIC and section.sh_entsize > 0 then
      local strings = sections[section.sh_link + 1]
      d:seek(section.sh_offset)
      d:array("dynamic", section.sh_size // section.sh_entsize, function(d, index)
        d:seek(section.sh_offset + (index - 1) * section.sh_entsize)
        local tag = d:enum("d_tag", sword_t, DT)
        local value = addr("d_val")
        if DT_IS_STRING[tag] and strings ~= nil and math.ult(value, strings.sh_size) then
          d:at(strings.sh_offset + value, function()
            d:cstring("string", strings.sh_size - value)
          end)
        end
      end)
    end
  end

  -- Code, for the disassembler: whole executable sections and, when the
  -- symbol table allows it, one field per function.
  local arch = ARCH[header.e_machine]
  if arch ~= nil and #sections > 0 then
    d:struct("code", function(d)
      for _, section in ipairs(sections) do
        if section.sh_type == SHT_PROGBITS and section.sh_flags & SHF_EXECINSTR ~= 0 and section.sh_size > 0 then
          d:seek(section.sh_offset)
          d:code(clean(section.name) or "code", section.sh_size, arch, section.sh_addr)
        end
      end
    end)

    if #functions > 0 then
      d:struct("functions", function(d)
        for _, fn in ipairs(functions) do
          local home = sections[fn.home + 1]
          -- Skip anything that does not lie inside the bytes of its section.
          if home ~= nil and home.sh_type == SHT_PROGBITS and not math.ult(fn.value, home.sh_addr) then
            local inside = fn.value - home.sh_addr
            if not math.ult(home.sh_size, inside + fn.size) and not math.ult(inside + fn.size, inside) then
              d:seek(home.sh_offset + inside)
              d:code(fn.name, fn.size, arch, fn.value)
            end
          end
        end
      end)
    end
  end
end)
