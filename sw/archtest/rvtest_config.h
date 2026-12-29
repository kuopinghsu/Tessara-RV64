// What the architecture tests may use on Tessara-RV64
#define RVMODEL_ACCESS_FAULT_ADDRESS -0x70000000    // over 40 bits; the tests need 32 bits with sign, and stores to I/O never fault
#define RVMODEL_PMP_GRAIN 10                        // 4 KiB regions: 2^(10 + 2) bytes
#define RVMODEL_NUM_PMPS 16
#define F_SUPPORTED
#define D_SUPPORTED
#define ZBA_SUPPORTED
#define ZBB_SUPPORTED
#define ZBS_SUPPORTED
#define ZAAMO_SUPPORTED
#define ZALRSC_SUPPORTED
#define ZIHPM_SUPPORTED
#define ZICBOM_SUPPORTED
#define ZICBOZ_SUPPORTED
#define ZFA_SUPPORTED
#define ZFHMIN_SUPPORTED
#define ZCB_SUPPORTED
#define ZCA_SUPPORTED
#define ZCD_SUPPORTED
#define S_SUPPORTED
#define SV39_SUPPORTED
#define TIME_CSR_IMPLEMENTED 1
