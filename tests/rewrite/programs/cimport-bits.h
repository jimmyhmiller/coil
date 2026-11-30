/* Bitfields for tests/programs/core-cimport-bits.coil. */
struct flags {
  unsigned int ready : 1;
  unsigned int mode : 3;
  int level : 5;
  unsigned char tag;
  unsigned int wide : 20;
};
