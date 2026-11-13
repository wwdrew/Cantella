/* PROTOTYPE — throwaway. Sets TITLE and SPIKE_CUSTOM (optional value in argv[2]) via TagLib's generic property API. */
#include <stdio.h>
#include <taglib/tag_c.h>

int main(int argc, char **argv) {
  TagLib_File *f = taglib_file_new(argv[1]);
  if (!f || !taglib_file_is_valid(f)) { fprintf(stderr, "taglib: cannot open\n"); return 1; }
  taglib_property_set(f, "TITLE", "SPIKE TITLE");
  taglib_property_set(f, "SPIKE_CUSTOM", argc > 2 ? argv[2] : "x");
  int ok = taglib_file_save(f);
  taglib_file_free(f);
  return ok ? 0 : 1;
}
