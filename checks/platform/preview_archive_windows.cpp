// Standalone Windows smoke/regression test. From an x64 VS Developer Prompt:
// cl /nologo /EHsc /W4 /WX /std:c++17 /DDF_ARCHIVE_TEST
//   checks\platform\preview_archive_windows.cpp windows\runner\preview_archive.cpp
// Run the executable with one NEW, absolute scratch directory on local NTFS.
#include <windows.h>

#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <stdexcept>
#include <string>

#include "../../windows/runner/preview_archive.h"

namespace fs = std::filesystem;
using preview_archive::Archive;
using preview_archive::ArchiveUntil;
namespace {
const fs::path db = L"dear_friend.db", wal = L"dear_friend.db-wal",
               shm = L"dear_friend.db-shm", arc = L"dear_friend_preview_recovery",
               mark = L".df-archive-v1";
void Check(bool b, const char* msg) { if (!b) throw std::runtime_error(msg); }
void Error(const char* actual, const char* want) {
  if (!actual || std::string(actual) != want) {
    std::cerr << "Expected " << want << "; received " << (actual ? actual : "success") << '\n';
    throw std::runtime_error("error code");
  }
}
void Write(const fs::path& path, const char* value) {
  std::ofstream f(path, std::ios::binary);
  f << value;
  Check(static_cast<bool>(f), "fixture write");
}
std::string Read(const fs::path& p) {
  std::ifstream f(p, std::ios::binary);
  Check(static_cast<bool>(f), "fixture open");
  return {std::istreambuf_iterator<char>(f), {}};
}
fs::path Set(const fs::path& root, const char* name) {
  const fs::path p = root / name;
  Check(fs::create_directory(p), "new fixture");
  Write(p / db, "main content"); Write(p / wal, "uncheckpointed WAL"); Write(p / shm, "SHM");
  return p;
}
void Original(const fs::path& p) {
  Check(Read(p/db) == "main content" && Read(p/wal) == "uncheckpointed WAL" &&
        Read(p/shm) == "SHM", "original files changed");
}
void Finished(const fs::path& p) {
  Check(!fs::exists(p/db) && !fs::exists(p/wal) && !fs::exists(p/shm) &&
        !fs::exists(p/arc/mark), "residual archive state");
  Original(p / arc);
}
// Use the SQLite distribution shipped with Windows (only for this test). Terminate
// the fixture WRITER process without closing SQLite to leave a genuine WAL bundle.
struct Sqlite {
  HMODULE dll = LoadLibraryExW(L"winsqlite3.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
  template<typename T> T Func(const char* n) {
    FARPROC f = dll ? GetProcAddress(dll, n) : nullptr;
    Check(f != nullptr, "Windows SQLite SDK DLL unavailable");
    T p{};
    static_assert(sizeof(p) == sizeof(f));
    std::memcpy(&p, &f, sizeof(p)); return p;
  }
  using Callback = int(__cdecl*)(void*, int, char**, char**);
  using Open = int(__cdecl*)(const char*, void**, int, const char*);
  using Exec = int(__cdecl*)(void*, const char*, Callback, void*, char**);
  using Close = int(__cdecl*)(void*);
  Open open = Func<Open>("sqlite3_open_v2");
  Exec exec = Func<Exec>("sqlite3_exec");
  Close close = Func<Close>("sqlite3_close");
  ~Sqlite() { if (dll) FreeLibrary(dll); }
};
void* Connect(Sqlite& sql, const fs::path& f, bool create) {
  void* c{};
  Check(sql.open(f.u8string().c_str(), &c, create ? 6 : 1, nullptr) == 0, "SQLite open"); return c;
}
void PrepareWal(const fs::path& p) {
  Sqlite sql;
  void* c = Connect(sql, p/db, true);
  Check(sql.exec(c, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;"
      "CREATE TABLE sample(value); INSERT INTO sample VALUES('only in WAL');",
      nullptr, nullptr, nullptr) == 0, "WAL transaction");
  Check(fs::file_size(p/wal) > 32 && fs::exists(p/shm), "genuine WAL and SHM");
  Error(Archive(p.wstring()), "busy");
  ExitProcess(17);  // simulate the old application's crash, fixture only
}
void RealWal(const fs::path& p, const fs::path& exe) {
  Check(fs::create_directory(p),"create WAL scenario");
  std::wstring cmd = L"\"" + exe.wstring() + L"\" --wal-writer \"" + p.wstring() + L"\"";
  STARTUPINFOW si{}; si.cb = sizeof(si); PROCESS_INFORMATION pi{};
  Check(CreateProcessW(exe.c_str(), cmd.data(), nullptr,nullptr,FALSE,
                       CREATE_NO_WINDOW,nullptr,nullptr,&si,&pi) != FALSE,"launch fixture");
  DWORD code = 0;
  const bool done = WaitForSingleObject(pi.hProcess, 15000) == WAIT_OBJECT_0 &&
                    GetExitCodeProcess(pi.hProcess, &code);
  CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
  Check(done && code == 17, "WAL writer did not create fixture");
  const auto a = Read(p/db), b = Read(p/wal), c = Read(p/shm);
  Check(Archive(p.wstring()) == nullptr,"archive genuine WAL");
  Check(Read(p/arc/db) == a && Read(p/arc/wal) == b && Read(p/arc/shm) == c, "WAL binary equality");
  Sqlite sql; void* reader = Connect(sql,p/arc/db,false); bool saw = false;
  Check(sql.exec(reader,"SELECT value FROM sample;", [](void* out,int n,char** row,char**) -> int {
    *static_cast<bool*>(out) = n == 1 && row[0] && std::string(row[0]) == "only in WAL"; return 0;
  }, &saw, nullptr) == 0 && saw, "recover uncheckpointed transaction");
  Check(sql.close(reader) == 0, "close reader");
}
void OldProcess(const fs::path& root, const fs::path& exe) {
  const auto profile = Set(root, "old-app");
  const auto mock = root / L"df_archive_old_fixture.exe";
  Check(fs::copy_file(exe, mock), "create synthetic old binary");
  const auto event_name = L"Local\\df_archive_test_" + std::to_wstring(GetCurrentProcessId());
  HANDLE quit = CreateEventW(nullptr, TRUE, FALSE, event_name.c_str());
  Check(quit != nullptr, "fixture event");
  std::wstring cmd = L"\"" + mock.wstring() + L"\" --hold " + event_name;
  STARTUPINFOW si{}; si.cb = sizeof(si); PROCESS_INFORMATION pi{};
  Check(CreateProcessW(mock.c_str(),cmd.data(),nullptr,nullptr,FALSE,CREATE_NO_WINDOW,
                       nullptr,nullptr,&si,&pi) != FALSE, "start old-process fixture");
  const char* outcome = Archive(profile.wstring());
  SetEvent(quit);
  const auto wait = WaitForSingleObject(pi.hProcess, 15000);
  CloseHandle(quit); CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
  Check(wait == WAIT_OBJECT_0, "fixture exit");
  Error(outcome,"busy"); Original(profile);
  Check(!fs::exists(profile/arc),"old app guard must precede archive creation");
}
void Tests(const fs::path& root, const fs::path& exe) {
  Check(root.is_absolute() && fs::create_directory(root),"provide a NEW absolute scratch directory");
  auto p = Set(root, "normal");
  Check(!Archive(p.wstring()), "archive"); Finished(p);
  p = root/"db-only"; Check(fs::create_directory(p),"new db only"); Write(p/db, "db");
  Check(!Archive(p.wstring()) && Read(p/arc/db)=="db" && !fs::exists(p/arc/wal),"db only");
  for (unsigned n : {1u,2u,3u}) {
    const auto name = std::string("interrupted-")+std::to_string(n); p = Set(root, name.c_str());
    Error(ArchiveUntil(p.wstring(),n),"io");
    Check(fs::exists(p/arc/mark) && !fs::exists(p/db) && fs::exists(p/arc/db),"marker ordering");
    Check(!Archive(p.wstring()),"resume archive"); Finished(p);
  }
  p = Set(root, "locked-sidecar");
  const auto live = CreateFileW((p/wal).c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_WRITE,
                               nullptr,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,nullptr);
  Check(live != INVALID_HANDLE_VALUE,"hold fixture reader");
  Error(Archive(p.wstring()), "busy"); CloseHandle(live); Original(p);
  Check(!fs::exists(p/arc/mark) && !Archive(p.wstring()),"retry unlocked reader"); Finished(p);
  p = Set(root,"conflict"); fs::create_directory(p/arc); Write(p/arc/db,"other");
  Error(Archive(p.wstring()),"conflict"); Check(Read(p/arc/db)=="other","conflict overwritten"); Original(p);
  p = Set(root,"extra"); fs::create_directory(p/arc); Write(p/arc/L"unknown","keep");
  Error(Archive(p.wstring()),"conflict"); Original(p);
  p = Set(root,"partial-replaced"); Error(ArchiveUntil(p.wstring(),1),"io");
  fs::rename(p/wal,p/"uncorrelated"); Write(p/wal,"replacement file");
  Error(Archive(p.wstring()),"conflict"); Check(fs::exists(p/arc/mark) && Read(p/wal)=="replacement file","wrong identity");
  p = Set(root,"old-reappeared"); Error(ArchiveUntil(p.wstring(),1),"io");
  Write(p/db,"new old db"); Error(Archive(p.wstring()),"conflict"); Check(Read(p/db)=="new old db","recreated db overwritten");
  p = Set(root,"bad-marker"); fs::create_directory(p/arc); Write(p/arc/mark,"damaged");
  Error(Archive(p.wstring()),"conflict"); Original(p);
  p = Set(root,"hardlink"); fs::create_hard_link(p/wal,root/L"other-link");
  Error(Archive(p.wstring()),"conflict"); Original(p);
  p = Set(root,"journal"); Write(p/L"dear_friend.db-journal","hot");
  Error(Archive(p.wstring()),"conflict"); Original(p);
  p = Set(root,"protected"); Write(p/L"dear_friend_v17.db","isolated target");
  Error(Archive(p.wstring()),"conflict"); Original(p);
  p = Set(root,"linked-dir");
  const auto link = root/"link";
  if (CreateSymbolicLinkW(link.c_str(), p.c_str(), SYMBOLIC_LINK_FLAG_DIRECTORY | 2u)) {
    Error(Archive(link.wstring()),"conflict"); Original(p);
  } else { std::cout << "Directory symlink test skipped (requires OS permission).\n"; }
  Error(Archive(L"..\\relative"),"unsupported");
  OldProcess(root,exe);
  RealWal(root/"sqlite",exe);
}
}  // namespace
int wmain(int argc, wchar_t** argv) {
  try {
    if (argc == 3 && std::wstring(argv[1]) == L"--hold") {
      HANDLE event = OpenEventW(SYNCHRONIZE, FALSE, argv[2]);
      if (!event) return 2;
      const DWORD outcome = WaitForSingleObject(event, 10000);
      CloseHandle(event);
      return outcome == WAIT_OBJECT_0 ? 0 : 2;
    }
    if (argc == 3 && std::wstring(argv[1]) == L"--wal-writer") PrepareWal(argv[2]);
    Check(argc == 2, "usage: preview_archive_windows.exe <NEW scratch dir>");
    Tests(argv[1], fs::absolute(argv[0]));
    std::cout << "Windows recovery native tests passed.\n";
    return 0;
  } catch (const std::exception& e) { std::cerr << "FAIL: " << e.what() << '\n'; return 1; }
}
