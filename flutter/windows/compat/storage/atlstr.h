#pragma once

#include <windows.h>
#include <stdexcept>
#include <string>

// Compatibility for the plugin's WinCred target names only. No password
// conversion or storage logic here. Match ATL's default ANSI code page.
class CA2W final {
  std::wstring value_;

 public:
  wchar_t* m_psz;
  explicit CA2W(const char* text) {
    const int count = MultiByteToWideChar(CP_ACP, 0, text, -1, nullptr, 0);
    if (count <= 0) throw std::runtime_error("Invalid credential name");
    value_.resize(count);
    if (!MultiByteToWideChar(CP_ACP, 0, text, -1, value_.data(), count))
      throw std::runtime_error("Invalid credential name");
    m_psz = value_.data();
  }
  CA2W(const CA2W&) = delete;
  CA2W& operator=(const CA2W&) = delete;
};

inline std::string CW2A(const wchar_t* text) {
  const int count = WideCharToMultiByte(CP_ACP, 0, text, -1, nullptr, 0,
                                        nullptr, nullptr);
  if (count <= 0) throw std::runtime_error("Invalid credential name");
  std::string value(count, '\0');
  if (!WideCharToMultiByte(CP_ACP, 0, text, -1, value.data(), count,
                           nullptr, nullptr))
    throw std::runtime_error("Invalid credential name");
  value.pop_back();
  return value;
}
