#include "preview_archive.h"

#include <windows.h>
#include <tlhelp32.h>

#include <array>
#include <cstddef>
#include <cstring>
#include <string>
#include <utility>
#include <vector>

namespace preview_archive {
namespace {
using Path = std::wstring;
constexpr wchar_t kArchive[] = L"dear_friend_preview_recovery";
constexpr wchar_t kMarker[] = L".df-archive-v1";
constexpr std::array<const wchar_t*, 3> kNames = {
    L"dear_friend.db", L"dear_friend.db-wal", L"dear_friend.db-shm"};
constexpr DWORD kMagic = 0x31414644;  // DFA1, little endian.
struct Id {
  DWORD vol, high, low, size_high, size_low, time_high, time_low;
};
struct Manifest {
  DWORD magic, files;
  std::array<Id, 3> ids;
};
static_assert(sizeof(Manifest) == 92, "keep on-disk format stable");
struct Fail { const char* code; };
[[noreturn]] void Stop(const char* code) { throw Fail{code}; }
[[noreturn]] void WinError(DWORD e = GetLastError()) {
  if (e == ERROR_SHARING_VIOLATION || e == ERROR_LOCK_VIOLATION ||
      e == ERROR_USER_MAPPED_FILE) Stop("busy");
  if (e == ERROR_ALREADY_EXISTS || e == ERROR_FILE_EXISTS) Stop("conflict");
  Stop("io");
}
class Handle {
 public:
  explicit Handle(HANDLE v = INVALID_HANDLE_VALUE) : h(v) {}
  Handle(const Handle&) = delete;
  Handle& operator=(const Handle&) = delete;
  Handle(Handle&& o) noexcept : h(o.h) { o.h = INVALID_HANDLE_VALUE; }
  Handle& operator=(Handle&& o) noexcept {
    if (this != &o) { Close(); h = o.h; o.h = INVALID_HANDLE_VALUE; }
    return *this;
  }
  ~Handle() { Close(); }
  bool valid() const { return h != INVALID_HANDLE_VALUE; }
  void Close() { if (valid()) CloseHandle(h); h = INVALID_HANDLE_VALUE; }
  HANDLE h;
};

bool Same(const Path& a, const Path& b) {
  return CompareStringOrdinal(a.c_str(), -1, b.c_str(), -1, TRUE) == CSTR_EQUAL;
}
// Builds before v1.3.5 predate the app mutex. Check all sessions for the
// distributed old executable names, without inspecting paths, process memory,
// or private data. A process list is NOT a locking mechanism: the exclusive
// group handles below still protect each SQLite file, including against renamed
// programs. Nobody is terminated; even an unrelated matching name fails closed.
void CheckOtherInstances() {
  Handle snapshot(CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0));
  if (!snapshot.valid()) WinError();
  PROCESSENTRY32W p{};
  p.dwSize = sizeof(p);
  if (!Process32FirstW(snapshot.h, &p)) WinError();
  do {
    if (p.th32ProcessID == GetCurrentProcessId()) continue;
#ifdef DF_ARCHIVE_TEST
    // Only look for the synthetic child during native tests.
    const bool other = Same(p.szExeFile, L"df_archive_old_fixture.exe");
#else
    const bool other = Same(p.szExeFile, L"DearFriend.exe") ||
                       Same(p.szExeFile, L"a_friend.exe");
#endif
    if (other) Stop("busy");
  } while (Process32NextW(snapshot.h, &p));
  if (GetLastError() != ERROR_NO_MORE_FILES) WinError();
}
bool Exists(const Path& p) {
  if (GetFileAttributesW(p.c_str()) != INVALID_FILE_ATTRIBUTES) return true;
  const DWORD e = GetLastError();
  if (e == ERROR_FILE_NOT_FOUND) return false;
  WinError(e);
}
Path Canonical(const Path& p) {
  if (p.size() < 4 || p.size() > MAX_PATH - 65 ||
      !( (p[0] >= L'A' && p[0] <= L'Z') || (p[0] >= L'a' && p[0] <= L'z')) ||
      p[1] != L':' || p[2] != L'\\' || p.find(L'\0') != Path::npos ||
      p.find_first_of(L":/*?<>\"|", 2) != Path::npos || p.back() == L'\\')
    Stop("unsupported");
  wchar_t full[MAX_PATH]{};
  const DWORD n = GetFullPathNameW(p.c_str(), MAX_PATH, full, nullptr);
  if (!n || n >= MAX_PATH || !Same(p, full)) Stop("unsupported");
  const Path root = p.substr(0, 3);
  wchar_t fs[40]{};
  if (GetDriveTypeW(root.c_str()) != DRIVE_FIXED ||
      !GetVolumeInformationW(root.c_str(), nullptr, 0, nullptr, nullptr,
                             nullptr, fs, 40) || !Same(fs, L"NTFS"))
    Stop("unsupported");
  return p;
}
void CheckPath(HANDLE h, const Path& expected) {
  wchar_t buf[2 * MAX_PATH]{};
  const DWORD n = GetFinalPathNameByHandleW(h, buf, 2 * MAX_PATH,
                                            FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
  if (!n || n >= 2 * MAX_PATH) Stop("unsupported");
  if (!Same(buf, L"\\\\?\\" + expected)) Stop("conflict");
}
BY_HANDLE_FILE_INFORMATION Inspect(HANDLE h, bool dir) {
  BY_HANDLE_FILE_INFORMATION i{};
  if (!GetFileInformationByHandle(h, &i)) WinError();
  if (GetFileType(h) != FILE_TYPE_DISK ||
      (i.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE)) ||
      ((i.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) != dir ||
      (!dir && i.nNumberOfLinks != 1)) Stop("conflict");
  return i;
}
Handle OpenDir(const Path& p) {
  Handle h(CreateFileW(p.c_str(), FILE_READ_ATTRIBUTES,
                       FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                       OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS |
                       FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
  if (!h.valid()) WinError();
  Inspect(h.h, true);
  CheckPath(h.h, p);
  return h;
}
Handle OpenFile(const Path& p, DWORD access = DELETE | FILE_READ_ATTRIBUTES,
                DWORD disposition = OPEN_EXISTING) {
  Handle h(CreateFileW(p.c_str(), access, 0, nullptr, disposition,
                       FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_WRITE_THROUGH,
                       nullptr));
  if (!h.valid()) WinError();
  Inspect(h.h, false);
  CheckPath(h.h, p);
  return h;
}
Id Identity(HANDLE h) {
  const auto i = Inspect(h, false);
  if (i.nFileIndexLow == 0 && i.nFileIndexHigh == 0) Stop("unsupported");
  return {i.dwVolumeSerialNumber, i.nFileIndexHigh, i.nFileIndexLow,
          i.nFileSizeHigh, i.nFileSizeLow, i.ftLastWriteTime.dwHighDateTime,
          i.ftLastWriteTime.dwLowDateTime};
}
void AllowedArchive(const Path& dir) {
  WIN32_FIND_DATAW entry{};
  const HANDLE search = FindFirstFileW((dir + L"\\*").c_str(), &entry);
  if (search == INVALID_HANDLE_VALUE) {
    if (GetLastError() == ERROR_FILE_NOT_FOUND) return;
    WinError();
  }
  bool ok = true;
  do {
    const Path name = entry.cFileName;
    if (name == L"." || name == L"..") continue;
    bool found = name == kMarker;
    for (const auto* f : kNames) found |= name == f;
    if (!found || (entry.dwFileAttributes &
                  (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) {
      ok = false; break;
    }
  } while (FindNextFileW(search, &entry));
  const DWORD e = GetLastError();
  FindClose(search);
  if (!ok) Stop("conflict");
  if (e != ERROR_NO_MORE_FILES) WinError(e);
}
void CheckHazards(const Path& support) {
  for (const auto* n : {L"dear_friend.db-journal", L"dear_friend_v17.db",
                        L"dear_friend_v17.db-wal", L"dear_friend_v17.db-shm",
                        L"dear_friend_v17.db-journal"}) {
    if (Exists(support + L"\\" + n)) Stop("conflict");
  }
}
void Rename(HANDLE h, const Path& to) {
  const DWORD n = static_cast<DWORD>(to.size() * sizeof(wchar_t));
  const DWORD total = static_cast<DWORD>(offsetof(FILE_RENAME_INFO, FileName)) +
                      n + sizeof(wchar_t);
  std::vector<BYTE> bytes(total, 0);
  auto* info = reinterpret_cast<FILE_RENAME_INFO*>(bytes.data());
  info->ReplaceIfExists = FALSE;
  info->RootDirectory = nullptr;
  info->FileNameLength = n;
  std::memcpy(info->FileName, to.data(), n);
  if (!SetFileInformationByHandle(h, FileRenameInfo, info, total)) WinError();
}
Manifest ReadIntent(HANDLE h) {
  Manifest m{};
  DWORD n = 0;
  LARGE_INTEGER size{};
  if (!GetFileSizeEx(h, &size)) WinError();
  if (size.QuadPart != sizeof(m)) Stop("conflict");
  if (!ReadFile(h, &m, sizeof(m), &n, nullptr)) WinError();
  if (n != sizeof(m) || m.magic != kMagic || !(m.files & 1) ||
      (m.files & ~7u)) Stop("conflict");
  return m;
}
void WriteIntent(HANDLE h, const Manifest& m) {
  DWORD n = 0;
  if (!WriteFile(h, &m, sizeof(m), &n, nullptr) || n != sizeof(m) ||
      !FlushFileBuffers(h)) Stop("io");
}
// Never copy or rewrite a SQLite file: obtain every handle with zero sharing,
// then rename those very handles with replacement disabled. The persistent
// record lets a new process verify names/identities on both sides after a crash.
void Run(const Path& argument, unsigned stop_after) {
  const Path dir = Canonical(argument);
  CheckOtherInstances();
  std::vector<Handle> anchors;
  anchors.push_back(OpenDir(dir.substr(0, 3)));
  for (size_t i = 3; i <= dir.size(); ++i)
    if (i == dir.size() || dir[i] == L'\\')
      anchors.push_back(OpenDir(dir.substr(0, i)));
  CheckHazards(dir);
  const Path archive = dir + L"\\" + kArchive;
  if (!Exists(archive)) {
    if (!Exists(dir + L"\\" + kNames[0])) Stop("conflict");
    if (!CreateDirectoryW(archive.c_str(), nullptr)) WinError();
  }
  anchors.push_back(OpenDir(archive));
  AllowedArchive(archive);
  const Path intent = archive + L"\\" + kMarker;
  const bool resume = Exists(intent);
  Handle marker;
  Manifest expected{};
  if (resume) {
    marker = OpenFile(intent, GENERIC_READ | DELETE);
    expected = ReadIntent(marker.h);
  }
  Manifest seen{kMagic, 0, {}};
  std::array<Handle, 3> locked;
  std::array<bool, 3> at_old{};
  for (size_t i = 0; i < kNames.size(); ++i) {
    const Path old = dir + L"\\" + kNames[i], saved = archive + L"\\" + kNames[i];
    at_old[i] = Exists(old);
    const bool at_new = Exists(saved);
    if (at_new && (!resume || at_old[i])) Stop("conflict");
    if (at_old[i] || at_new) {
      locked[i] = OpenFile(at_old[i] ? old : saved,
                           GENERIC_READ | DELETE | FILE_READ_ATTRIBUTES);
      seen.files |= 1u << i;
      seen.ids[i] = Identity(locked[i].h);
    }
  }
  if (!(seen.files & 1u)) Stop("conflict");
  if (resume) {
    if (std::memcmp(&seen, &expected, sizeof(seen))) Stop("conflict");
  } else {
    marker = OpenFile(intent, GENERIC_READ | GENERIC_WRITE | DELETE, CREATE_NEW);
    WriteIntent(marker.h, seen);
  }
  unsigned moved = 0;
  for (size_t i = 0; i < locked.size(); ++i) {
    if (!at_old[i]) continue;
    CheckHazards(dir);
    CheckOtherInstances();
    Rename(locked[i].h, archive + L"\\" + kNames[i]);
    if (++moved == stop_after) Stop("io");  // Only nonzero in native tests.
  }
  for (size_t i = 0; i < locked.size(); ++i) {
    if (Exists(dir + L"\\" + kNames[i])) Stop("conflict");
    const Path saved = archive + L"\\" + kNames[i];
    if (locked[i].valid()) CheckPath(locked[i].h, saved);
    else if (Exists(saved)) Stop("conflict");
  }
  AllowedArchive(archive);
  CheckHazards(dir);
  FILE_DISPOSITION_INFO dispose{TRUE};
  if (!SetFileInformationByHandle(marker.h, FileDispositionInfo, &dispose,
                                  sizeof(dispose))) WinError();
}
const char* DoArchive(const Path& support, unsigned after) {
  try { Run(support, after); return nullptr; }
  catch (const Fail& f) { return f.code; }
  catch (...) { return "io"; }
}
}  // namespace
const char* Archive(const std::wstring& support) { return DoArchive(support, 0); }
#ifdef DF_ARCHIVE_TEST
const char* ArchiveUntil(const std::wstring& support, unsigned moved) {
  return DoArchive(support, moved);
}
#endif
}  // namespace preview_archive
