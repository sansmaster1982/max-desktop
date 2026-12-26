#pragma once

#include <windows.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <memory>

class OutgoingShare {
 public:
  OutgoingShare(flutter::BinaryMessenger* messenger, HWND window);
  ~OutgoingShare();

 private:
  struct Request;
  std::unique_ptr<Request> request_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
};
