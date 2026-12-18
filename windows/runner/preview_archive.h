#ifndef RUNNER_PREVIEW_ARCHIVE_H_
#define RUNNER_PREVIEW_ARCHIVE_H_

#include <string>

namespace preview_archive {
// The returned stable error code has no path or user data. Null means success.
const char* Archive(const std::wstring& support);
#ifdef DF_ARCHIVE_TEST
const char* ArchiveUntil(const std::wstring& support, unsigned moved);
#endif
}  // namespace preview_archive
#endif
