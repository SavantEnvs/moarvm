/* decodestream: MoarVM's streaming decoder (what file handles, sockets and processes use to turn
 * incoming bytes into lines/chars), fed fuzz-chosen chunk boundaries and separators.
 * Input layout: byte 0 encoding, byte 1 operation mix, byte 2 translate_newlines/chomp flags,
 * then a sequence of chunks, each a length byte followed by that many bytes. */
#include "common.h"

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s <input>\n", argv[0]); return 2; }
    size_t len;
    unsigned char *data = read_input(argv[1], &len);
    if (len < 3) return 0;

    MVMInstance *instance = MVM_vm_create_instance();
    MVMThreadContext *tc = instance->main_thread;
    MVMObject *str_type = instance->VMString;

    MVMint32 enc = MVM_encoding_type_MIN + data[0] % (MVM_encoding_type_MAX - MVM_encoding_type_MIN + 1);
    unsigned ops = data[1];
    MVMint32 translate_nl = data[2] & 1;
    MVMint32 chomp = (data[2] >> 1) & 1;

    MVMString *seps[3] = { NULL, NULL, NULL };
    MVMString *got = NULL;
    ROOT(seps[0]); ROOT(seps[1]); ROOT(seps[2]); ROOT(got);
    seps[0] = MVM_string_ascii_decode_nt(tc, str_type, "\n");
    seps[1] = MVM_string_ascii_decode_nt(tc, str_type, "\r\n");
    seps[2] = MVM_string_utf8_decode(tc, str_type, "\xe2\x80\xa8", 3);
    /* sep_from_strings replaces (frees) an existing separator set, so start from the default set
     * the way MoarVM's own I/O handles do. */
    MVMDecodeStreamSeparators sep_spec;
    MVM_string_decode_stream_sep_default(tc, &sep_spec);
    MVM_string_decode_stream_sep_from_strings(tc, &sep_spec, seps, 3);

    MVMDecodeStream *ds = MVM_string_decodestream_create(tc, enc, 0, translate_nl);
    size_t pos = 3;
    unsigned step = 0;
    while (pos < len) {
        size_t clen = data[pos++];
        if (clen > len - pos) clen = len - pos;
        if (clen > 0) {
            /* add_bytes takes ownership of the buffer. */
            MVMuint8 *chunk = MVM_malloc(clen);
            memcpy(chunk, data + pos, clen);
            MVM_string_decodestream_add_bytes(tc, ds, chunk, (MVMint32)clen);
        }
        pos += clen;
        switch ((ops >> (2 * (step++ % 4))) & 3) {
            case 0: got = MVM_string_decodestream_get_until_sep(tc, ds, &sep_spec, chomp); break;
            case 1: got = MVM_string_decodestream_get_chars(tc, ds, 1 + (MVMint32)(clen % 7), 0); break;
            case 2: got = MVM_string_decodestream_get_available(tc, ds); break;
            case 3: {
                MVMuint8 *buf = NULL;
                MVM_string_decodestream_bytes_to_buf(tc, ds, &buf, 1 + (MVMint32)(clen % 5));
                MVM_free(buf);
                break;
            }
        }
    }
    got = MVM_string_decodestream_get_until_sep_eof(tc, ds, &sep_spec, chomp);
    got = MVM_string_decodestream_get_all(tc, ds);
    MVM_string_decodestream_destroy(tc, ds);
    MVM_string_decode_stream_sep_destroy(tc, &sep_spec);

    MVM_gc_root_temp_pop_n(tc, 4);
    free(data);
    /* Tear down the way the moar CLI does (src/main.c): MVM_vm_exit runs the VM's exit
     * handlers and exits the process. */
    MVM_vm_exit(instance);
}
