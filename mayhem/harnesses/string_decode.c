/* string_decode: one-shot byte -> string decoding through MoarVM's public string API, then the
 * string operations a decoded, attacker-controlled string flows into (case mapping, normalization,
 * collation, search, numeric parsing) and re-encoding.
 * Input layout: byte 0 selects the encoding (MVM_encoding_type_MIN..MAX), byte 1 selects the
 * normalization form, the rest are the bytes to decode. */
#include "common.h"

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s <input>\n", argv[0]); return 2; }
    size_t len;
    unsigned char *data = read_input(argv[1], &len);
    if (len < 2) return 0;

    MVMInstance *instance = MVM_vm_create_instance();
    MVMThreadContext *tc = instance->main_thread;
    MVMObject *str_type = instance->VMString;

    MVMint64 enc = MVM_encoding_type_MIN + data[0] % (MVM_encoding_type_MAX - MVM_encoding_type_MIN + 1);
    static const MVMNormalization forms[] = { MVM_NORMALIZE_NFD, MVM_NORMALIZE_NFKD,
        MVM_NORMALIZE_NFC, MVM_NORMALIZE_NFKC, MVM_NORMALIZE_NFG };
    MVMNormalization form = forms[data[1] % 5];
    char *bytes = (char *)data + 2;
    MVMint64 nbytes = (MVMint64)len - 2;

    MVMString *s = NULL, *u = NULL, *l = NULL, *f = NULL, *t = NULL, *needle = NULL, *flip = NULL;
    ROOT(s); ROOT(u); ROOT(l); ROOT(f); ROOT(t); ROOT(needle); ROOT(flip);

    s = MVM_string_decode(tc, str_type, bytes, nbytes, enc);

    /* Case mapping and collation. */
    u = MVM_string_uc(tc, s);
    l = MVM_string_lc(tc, s);
    f = MVM_string_fc(tc, s);
    t = MVM_string_tc(tc, s);
    flip = MVM_string_flip(tc, s);
    MVM_string_compare(tc, u, l);
    MVM_unicode_string_compare(tc, s, f, 85, 0, 0);
    MVM_unicode_string_compare(tc, l, t, 1, 0, 0);

    /* Substring search: the second half of the string in the whole string. */
    MVMuint32 graphs = MVM_string_graphs(tc, s);
    needle = MVM_string_substring(tc, s, graphs / 2, -1);
    MVM_string_index(tc, s, needle, 0);
    if (graphs) MVM_string_index_from_end(tc, flip, needle, graphs - 1);

    /* Normalize the codepoints to the selected form. */
    {
        MVMNormalizer norm;
        MVMCodepointIter ci;
        MVM_unicode_normalizer_init(tc, &norm, form);
        MVM_string_ci_init(tc, &ci, s, 0, 0);
        while (MVM_string_ci_has_more(tc, &ci)) {
            MVMCodepoint out;
            MVMint32 ready = MVM_unicode_normalizer_process_codepoint(tc, &norm,
                MVM_string_ci_get_codepoint(tc, &ci), &out);
            while (ready > 1) { MVM_unicode_normalizer_get_codepoint(tc, &norm); ready--; }
        }
        MVM_unicode_normalizer_eof(tc, &norm);
        while (!MVM_unicode_normalizer_empty(tc, &norm))
            MVM_unicode_normalizer_get_codepoint(tc, &norm);
        MVM_unicode_normalizer_cleanup(tc, &norm);
    }

    /* Re-encode with the same encoding (replacement '?' so unencodable chars don't stop it). */
    {
        MVMString *repl = MVM_string_ascii_decode_nt(tc, str_type, "?");
        MVMuint64 out_size = 0;
        char *out = MVM_string_encode(tc, s, 0, -1, &out_size, enc, repl, 0);
        MVM_free(out);
    }

    /* Numeric parsing of the decoded text last: non-numeric text throws (and exits). */
    MVM_coerce_s_n(tc, s);

    MVM_gc_root_temp_pop_n(tc, 7);
    free(data);
    /* Tear down the way the moar CLI does (src/main.c): MVM_vm_exit runs the VM's exit
     * handlers and exits the process. */
    MVM_vm_exit(instance);
}
