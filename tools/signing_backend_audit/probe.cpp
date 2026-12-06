// Host-only probes against checksum-verified, UNMODIFIED upstream sources.
// Each invocation handles one synthetic in-memory input. No user IPA or key.
#include "common.h"
#include "json.h"
#include "mach-o.h"
#include "archo.h"
#include "signing.h"
#include <cstring>
#include <openssl/cms.h>
#include <openssl/rsa.h>
#include <openssl/x509.h>

static void require(bool condition)
{
    if (!condition) {
        std::cerr << "probe setup failed\n";
        std::exit(70);
    }
}

static void hex(const string& value)
{
    const char digits[] = "0123456789abcdef";
    for (unsigned char byte : value) {
        std::cout << digits[byte >> 4] << digits[byte & 15];
    }
    std::cout << "\n";
}

static void word(vector<uint8_t>& data, size_t index, uint32_t value)
{
    require(index + 4 <= data.size());
    for (size_t i = 0; i < 4; ++i) {
        data[index + i] = static_cast<uint8_t>(value >> (8 * i));
    }
}

static vector<uint8_t> header(size_t size, uint32_t count, uint32_t commands)
{
    require(size >= 32);
    vector<uint8_t> data(size, 0);
    word(data, 0, MH_MAGIC_64);
    word(data, 4, CPU_TYPE_ARM64);
    word(data, 12, MH_EXECUTE);
    word(data, 16, count);
    word(data, 20, commands);
    return data;
}

// This is ONLY a CMS signature-control oracle, not an Apple trust, resource-seal
// or full code-signature verifier. The self-signed key exists only in memory.
static void cmsContent(bool tamper)
{
    EVP_PKEY_CTX* keyContext = EVP_PKEY_CTX_new_id(EVP_PKEY_RSA, nullptr);
    require(keyContext != nullptr && EVP_PKEY_keygen_init(keyContext) == 1);
    require(EVP_PKEY_CTX_set_rsa_keygen_bits(keyContext, 2048) == 1);
    EVP_PKEY* key = nullptr;
    require(EVP_PKEY_keygen(keyContext, &key) == 1);
    EVP_PKEY_CTX_free(keyContext);
    X509* cert = X509_new();
    require(cert != nullptr && X509_set_version(cert, 2) == 1);
    require(ASN1_INTEGER_set(X509_get_serialNumber(cert), 1) == 1);
    require(X509_gmtime_adj(X509_getm_notBefore(cert), -60) != nullptr);
    require(X509_gmtime_adj(X509_getm_notAfter(cert), 3600) != nullptr);
    require(X509_set_pubkey(cert, key) == 1);
    X509_NAME* name = X509_get_subject_name(cert);
    require(X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC,
        reinterpret_cast<const unsigned char*>("Synthetic audit control"), -1, -1, 0) == 1);
    require(X509_set_issuer_name(cert, name) == 1 && X509_sign(cert, key, EVP_sha256()) > 0);
    const string original = "synthetic-profile-content";
    const string changed = "synthetic-profile-tampered";
    BIO* input = BIO_new_mem_buf(original.data(), static_cast<int>(original.size()));
    require(input != nullptr);
    CMS_ContentInfo* cms = CMS_sign(cert, key, nullptr, input, CMS_BINARY);
    require(cms != nullptr);
    BIO_free(input);
    if (tamper) {
        ASN1_OCTET_STRING** content = CMS_get0_content(cms);
        require(content != nullptr && *content != nullptr);
        require(ASN1_OCTET_STRING_set(*content,
            reinterpret_cast<const unsigned char*>(changed.data()), static_cast<int>(changed.size())) == 1);
    }
    unsigned char* encoded = nullptr;
    int length = i2d_CMS_ContentInfo(cms, &encoded);
    require(length > 0 && encoded != nullptr);
    const unsigned char* cursor = encoded;
    CMS_ContentInfo* decoded = d2i_CMS_ContentInfo(nullptr, &cursor, length);
    require(decoded != nullptr && cursor == encoded + length);
    BIO* verified = BIO_new(BIO_s_mem());
    require(verified != nullptr);
    // Verify a fresh decode of the EXACT bytes passed to upstream. Skip
    // certificate trust ONLY; retain content/signed-attribute verification.
    int result = CMS_verify(decoded, nullptr, nullptr, nullptr, verified,
        CMS_BINARY | CMS_NO_SIGNER_CERT_VERIFY);
    string extracted;
    bool accepted = ZSignAsset::GetCMSContent(
        string(reinterpret_cast<char*>(encoded), static_cast<size_t>(length)), extracted);
    require(accepted && extracted == (tamper ? changed : original));
    std::cout << "upstream_content=accepted cms_signature="
              << (result == 1 ? "valid" : "invalid") << "\n";
    OPENSSL_free(encoded);
    BIO_free(verified);
    CMS_ContentInfo_free(decoded);
    CMS_ContentInfo_free(cms);
    X509_free(cert);
    EVP_PKEY_free(key);
}

int main(int argc, char** argv)
{
    require(argc == 2);
    string mode = argv[1];
    std::cerr << "probe_started=" << mode << "\n";
    if (mode == "der-narrow-control") {
        jvalue value;
        value["enabled"] = true;
        value["name"] = "caf\xc3\xa9";
        value["groups"].push_back("second");
        value["groups"].push_back("first");
        hex(ZSign::_DER(value));
    } else if (mode == "der-integer-one") {
        hex(ZSign::_DER(jvalue(1)));
    } else if (mode == "der-integer-128") {
        hex(ZSign::_DER(jvalue(128)));
    } else if (mode == "der-integer-zero") {
        hex(ZSign::_DER(jvalue(0)));
    } else if (mode == "der-invalid-plist") {
        string result;
        std::cout << "accepted=" << ZSign::SlotBuildDerEntitlements("not a plist", result) << "\n";
    } else if (mode == "cms-control" || mode == "cms-tampered") {
        cmsContent(mode == "cms-tampered");
    } else {
        vector<uint8_t> data;
        if (mode == "macho-control") {
            data = header(32, 0, 0);
        } else if (mode == "macho-truncated-magic") {
            data = {0xcf};
        } else if (mode == "macho-missing-command") {
            data = header(32, 1, 8);
        } else if (mode == "macho-zero-command-size") {
            data = header(40, 1, 8);
        } else if (mode == "macho-signature-past-end") {
            data = header(48, 1, 16);
            word(data, 32, LC_CODE_SIGNATURE);
            word(data, 36, 16);
            word(data, 40, 48);
            word(data, 44, 12);
        } else if (mode == "macho-empty-signature") {
            data = header(60, 1, 16);
            word(data, 32, LC_CODE_SIGNATURE);
            word(data, 36, 16);
            word(data, 40, 48);
            word(data, 44, 12);
            // Big-endian SuperBlob: magic, length=12, count=0 (no CodeDirectory/CMS).
            word(data, 48, 0xc00cdefa);
            data[55] = 12;
        } else if (mode == "macho-section-past-end") {
            data = header(184, 1, 152);
            word(data, 32, LC_SEGMENT_64);
            word(data, 36, 152);
            std::memcpy(data.data() + 40, "__TEXT", 6);
            word(data, 96, 1);
            std::memcpy(data.data() + 104, "__info_plist", 12);
            word(data, 144, 16); // section size
            word(data, 152, 184); // section file offset at EOF
        } else {
            std::cerr << "unknown probe\n";
            return 64;
        }
        // Exact heap allocation: spare vector capacity must not hide an overread.
        std::unique_ptr<uint8_t[]> bytes(new uint8_t[data.size()]);
        std::memcpy(bytes.get(), data.data(), data.size());
        ZArchO arch;
        bool accepted = arch.Init(bytes.get(), static_cast<uint32_t>(data.size()));
        bool reportedSigned = mode == "macho-empty-signature" && arch.IsSigned();
        std::cout << "accepted=" << accepted;
        if (mode == "macho-empty-signature") {
            std::cout << " reported_signed=" << reportedSigned;
        }
        std::cout << "\n";
    }
    return 0;
}
