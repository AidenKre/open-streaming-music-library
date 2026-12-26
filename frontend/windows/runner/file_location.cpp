#include "file_location.h"

// The shell headers need this one first.
#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shlobj.h>

#include <string>
#include <variant>

#include "utils.h"

namespace {

// Opens the folder of the file at |path| with the file marked.
bool MarkFile(const std::wstring& path) {
  PIDLIST_ABSOLUTE file = nullptr;
  if (FAILED(::SHParseDisplayName(path.c_str(), nullptr, &file, 0, nullptr))) {
    return false;
  }
  // With no items listed, the list's own item is the one marked.
  const HRESULT opened = ::SHOpenFolderAndSelectItems(file, 0, nullptr, 0);
  ::CoTaskMemFree(file);
  return SUCCEEDED(opened);
}

bool OpenFolder(const std::wstring& folder) {
  // "explore" is a verb of folders only, so a file is never run.
  const HINSTANCE opened = ::ShellExecuteW(nullptr, L"explore", folder.c_str(),
                                           nullptr, nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(opened) > 32;
}

}  // namespace

void ShowFiles(flutter::BinaryMessenger* messenger) {
  flutter::MethodChannel<flutter::EncodableValue> channel(
      messenger, "osml/file_location",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([](const auto& call, auto result) {
    const auto* path = std::get_if<std::string>(call.arguments());
    const bool marks = call.method_name() == "markFile";
    if (path == nullptr || (!marks && call.method_name() != "openFolder")) {
      result->NotImplemented();
      return;
    }
    const std::wstring wide = Utf16FromUtf8(*path);
    result->Success(
        flutter::EncodableValue(marks ? MarkFile(wide) : OpenFolder(wide)));
  });
}
