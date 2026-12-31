#include "instance_certificate.h"

#include "instance_certificate_validation.h"

static void certificate_call(FlMethodChannel*, FlMethodCall* call, gpointer) {
  if (g_strcmp0(fl_method_call_get_name(call), "validate") != 0) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  FlValue* args = fl_method_call_get_args(call);
  const bool valid = args && fl_value_get_type(args) == FL_VALUE_TYPE_UINT8_LIST &&
                     validate_instance_certificate(fl_value_get_uint8_list(args),
                                                   fl_value_get_length(args));
  g_autoptr(FlValue) result = fl_value_new_bool(valid);
  fl_method_call_respond_success(call, result, nullptr);
}

void register_instance_certificate_channel(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      messenger, "videre/instance_certificate", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, certificate_call, nullptr,
                                            nullptr);
}
