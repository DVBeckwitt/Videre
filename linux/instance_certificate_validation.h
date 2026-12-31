#ifndef VIDERE_INSTANCE_CERTIFICATE_VALIDATION_H_
#define VIDERE_INSTANCE_CERTIFICATE_VALIDATION_H_

#include <openssl/x509v3.h>

#include <algorithm>
#include <memory>
#include <vector>

inline bool validate_instance_certificate(const unsigned char* data,
                                          size_t size) {
  if (data == nullptr || size == 0 || size > 64 * 1024) return false;
  const unsigned char* cursor = data;
  std::unique_ptr<X509, decltype(&X509_free)> cert(
      d2i_X509(nullptr, &cursor, size), X509_free);
  if (!cert || cursor != data + size ||
      i2d_X509(cert.get(), nullptr) != static_cast<int>(size) ||
      X509_cmp_current_time(X509_get0_notBefore(cert.get())) != -1 ||
      X509_cmp_current_time(X509_get0_notAfter(cert.get())) != 1) {
    return false;
  }
  std::vector<unsigned char> encoded(size);
  auto* output = encoded.data();
  if (i2d_X509(cert.get(), &output) != static_cast<int>(size) ||
      !std::equal(encoded.begin(), encoded.end(), data)) {
    return false;
  }

  const auto flags = X509_get_extension_flags(cert.get());
  if (flags & (EXFLAG_INVALID | EXFLAG_CRITICAL)) return false;
  if (flags & EXFLAG_CA) {
    return !(flags & EXFLAG_KUSAGE) ||
           (X509_get_key_usage(cert.get()) & KU_KEY_CERT_SIGN);
  }

  // An individual server certificate must be self-signed and allow TLS.
  auto* key = X509_get0_pubkey(cert.get());
  return (flags & EXFLAG_SI) && key != nullptr &&
         X509_verify(cert.get(), key) == 1 &&
         (!(flags & EXFLAG_XKUSAGE) ||
          (X509_get_extended_key_usage(cert.get()) &
           (XKU_SSL_SERVER | XKU_ANYEKU)));
}

#endif  // VIDERE_INSTANCE_CERTIFICATE_VALIDATION_H_
