# Generated from Reference-LAPACK 3.12.1 sources and Julia 1.13.4 LinearAlgebra calls:
# `julia --project=gen/foreign gen/foreign/blas_lapack.jl LAPACK-SOURCE-DIR 3.12.1`. Do not edit.

"""
Effects of BLAS and LAPACK routines that LinearAlgebra calls, by `\\param` role comment of Reference-LAPACK source:
`[out]` argument written, `[in]` read, `[in,out]` both. Hidden string lengths after Fortran arguments hold no object.
"""
const BLAS_LAPACK_EFFECTS = Dict{Symbol,CallEffects}(
    :caxpy_64_ => CallEffects(; writes=[5], reads=[1, 2, 3, 4, 5, 6]),
    :cbdsqr_64_ => CallEffects(;
        writes=[6, 7, 8, 10, 12, 14, 15],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13],
    ),
    :ccopy_64_ => CallEffects(; writes=[4], reads=[1, 2, 3, 5]),
    :cgbmv_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :cgbtrf_64_ => CallEffects(; writes=[5, 7, 8], reads=[1, 2, 3, 4, 5, 6]),
    :cgbtrs_64_ => CallEffects(; writes=[9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :cgebak_64_ => CallEffects(; writes=[8, 10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :cgebal_64_ => CallEffects(; writes=[3, 5, 6, 7, 8], reads=[1, 2, 3, 4]),
    :cgebrd_64_ => CallEffects(; writes=[3, 5, 6, 7, 8, 9, 11], reads=[1, 2, 3, 4, 10]),
    :cgecon_64_ => CallEffects(; writes=[6, 7, 8, 9], reads=[1, 2, 3, 4, 5]),
    :cgees_64_ => CallEffects(;
        writes=[5, 7, 8, 9, 11, 13, 14, 15], reads=[1, 2, 3, 4, 5, 6, 10, 12]
    ),
    :cgeev_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11, 13, 14], reads=[1, 2, 3, 4, 5, 8, 10, 12]),
    :cgeevx_64_ => CallEffects(;
        writes=[6, 8, 9, 11, 13, 14, 15, 16, 17, 18, 19, 21, 22],
        reads=[1, 2, 3, 4, 5, 6, 7, 10, 12, 20],
    ),
    :cgehrd_64_ => CallEffects(; writes=[4, 6, 7, 9], reads=[1, 2, 3, 4, 5, 8]),
    :cgelqf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :cgels_64_ => CallEffects(; writes=[5, 7, 9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 10]),
    :cgelsd_64_ => CallEffects(;
        writes=[4, 6, 8, 10, 11, 13, 14, 15], reads=[1, 2, 3, 4, 5, 6, 7, 9, 12]
    ),
    :cgelsy_64_ => CallEffects(;
        writes=[4, 6, 8, 10, 11, 13, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 12]
    ),
    :cgemm_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :cgemmt_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :cgemqrt_64_ =>
        CallEffects(; writes=[11, 13, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :cgemv_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :cgeqlf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :cgeqp3_64_ => CallEffects(; writes=[3, 5, 6, 7, 9, 10], reads=[1, 2, 3, 4, 5, 8]),
    :cgeqrf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :cgeqrt3_64_ => CallEffects(; writes=[3, 5, 7], reads=[1, 2, 3, 4, 6]),
    :cgeqrt_64_ => CallEffects(; writes=[4, 6, 8, 9], reads=[1, 2, 3, 4, 5, 7]),
    :cgerc_64_ => CallEffects(; writes=[8], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :cgerqf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :cgeru_64_ => CallEffects(; writes=[8], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :cgesdd_64_ => CallEffects(;
        writes=[4, 6, 7, 9, 11, 13, 14, 15], reads=[1, 2, 3, 4, 5, 8, 10, 12]
    ),
    :cgesv_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 6, 7]),
    :cgesvd_64_ => CallEffects(;
        writes=[5, 7, 8, 10, 12, 14, 15], reads=[1, 2, 3, 4, 5, 6, 9, 11, 13]
    ),
    :cgesvx_64_ => CallEffects(;
        writes=[5, 7, 9, 10, 11, 12, 13, 15, 17, 18, 19, 20, 21, 22],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 16],
    ),
    :cgetrf_64_ => CallEffects(; writes=[3, 5, 6], reads=[1, 2, 3, 4]),
    :cgetri_64_ => CallEffects(; writes=[2, 5, 7], reads=[1, 2, 3, 4, 6]),
    :cgetrs_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :cgges3_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 13, 15, 17, 19, 20, 21],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 14, 16, 18],
    ),
    :cgges_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 13, 15, 17, 19, 20, 21],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 14, 16, 18],
    ),
    :cggev3_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 12, 14, 16, 17], reads=[1, 2, 3, 4, 5, 6, 7, 11, 13, 15]
    ),
    :cggev_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 12, 14, 16, 17], reads=[1, 2, 3, 4, 5, 6, 7, 11, 13, 15]
    ),
    :cgglse_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 12]
    ),
    :cggsvd3_64_ => CallEffects(;
        writes=[7, 8, 9, 11, 13, 14, 15, 17, 19, 21, 23, 24, 25],
        reads=[1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 16, 18, 20, 22],
    ),
    :cggsvd_64_ => CallEffects(;
        writes=[7, 8, 9, 11, 13, 14, 15, 17, 19, 21, 22, 23, 24],
        reads=[1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 16, 18, 20],
    ),
    :cgtsv_64_ => CallEffects(; writes=[3, 4, 5, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :cgttrf_64_ => CallEffects(; writes=[2, 3, 4, 5, 6, 7], reads=[1, 2, 3, 4]),
    :cgttrs_64_ => CallEffects(; writes=[9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :chbmv_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :cheev_64_ => CallEffects(; writes=[4, 6, 7, 9, 10], reads=[1, 2, 3, 4, 5, 8]),
    :cheevd_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11, 13], reads=[1, 2, 3, 4, 5, 8, 10, 12]),
    :cheevr_64_ => CallEffects(;
        writes=[5, 12, 13, 14, 16, 17, 19, 21, 23],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 15, 18, 20, 22],
    ),
    :chegvd_64_ => CallEffects(;
        writes=[5, 7, 9, 10, 12, 14, 16], reads=[1, 2, 3, 4, 5, 6, 7, 8, 11, 13, 15]
    ),
    :chemm_64_ => CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :chemv_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :cher2k_64_ =>
        CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :cher_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 6, 7]),
    :cherk_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :chesv_64_ => CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :chesv_rook_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :chetrd_64_ => CallEffects(; writes=[3, 5, 6, 7, 8, 10], reads=[1, 2, 3, 4, 9]),
    :chetrf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :chetrf_rook_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :chetri_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :chetri_rook_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :chetrs_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :chetrs_rook_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :chpmv_64_ => CallEffects(; writes=[8], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :chseqr_64_ =>
        CallEffects(; writes=[6, 8, 9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 9, 10, 12]),
    :clacpy_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 7]),
    :claic1_64_ => CallEffects(; writes=[7, 8, 9], reads=[1, 2, 3, 4, 5, 6]),
    :clarf_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :clarfg_64_ => CallEffects(; writes=[2, 3, 5], reads=[1, 2, 3, 4]),
    :cposv_64_ => CallEffects(; writes=[4, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :cpotrf_64_ => CallEffects(; writes=[3, 5], reads=[1, 2, 3, 4]),
    :cpotri_64_ => CallEffects(; writes=[3, 5], reads=[1, 2, 3, 4]),
    :cpotrs_64_ => CallEffects(; writes=[6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :cpstrf_64_ => CallEffects(; writes=[3, 5, 6, 8, 9], reads=[1, 2, 3, 4, 7]),
    :cptsv_64_ => CallEffects(; writes=[3, 4, 5, 7], reads=[1, 2, 3, 4, 5, 6]),
    :cpttrf_64_ => CallEffects(; writes=[2, 3, 4], reads=[1, 2, 3]),
    :cpttrs_64_ => CallEffects(; writes=[6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :crot_64_ => CallEffects(; writes=[2, 4], reads=[1, 2, 3, 4, 5, 6, 7]),
    :cscal_64_ => CallEffects(; writes=[3], reads=[1, 2, 3, 4]),
    :csrot_64_ => CallEffects(; writes=[2, 4], reads=[1, 2, 3, 4, 5, 6, 7]),
    :csyconv_64_ => CallEffects(; writes=[4, 7, 8], reads=[1, 2, 3, 4, 5, 6]),
    :csyconvf_rook_64_ => CallEffects(; writes=[4, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :csymm_64_ => CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :csymv_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :csyr2k_64_ =>
        CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :csyr_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 6, 7]),
    :csyrk_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :csysv_64_ => CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :csysv_rook_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :csytrf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :csytrf_rook_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :csytri_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :csytri_rook_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :csytrs_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :csytrs_rook_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :ctgsen_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 14, 16, 17, 18, 19, 20, 22, 24],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 12, 13, 14, 15, 21, 23],
    ),
    :ctrcon_64_ => CallEffects(; writes=[7, 8, 9, 10], reads=[1, 2, 3, 4, 5, 6]),
    :ctrevc_64_ => CallEffects(;
        writes=[5, 7, 9, 12, 13, 14, 15], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    ),
    :ctrexc_64_ => CallEffects(; writes=[3, 5, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :ctrmm_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :ctrmv_64_ => CallEffects(; writes=[7], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :ctrrfs_64_ => CallEffects(;
        writes=[12, 13, 14, 15, 16], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    ),
    :ctrsen_64_ => CallEffects(;
        writes=[5, 7, 9, 10, 11, 12, 13, 15], reads=[1, 2, 3, 4, 5, 6, 7, 8, 14]
    ),
    :ctrsm_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :ctrsv_64_ => CallEffects(; writes=[7], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :ctrsyl_64_ =>
        CallEffects(; writes=[10, 12, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :ctrtri_64_ => CallEffects(; writes=[4, 6], reads=[1, 2, 3, 4, 5]),
    :ctrtrs_64_ => CallEffects(; writes=[8, 10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :ctzrzf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :cunghr_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :cunglq_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :cungql_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :cungqr_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :cungrq_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :cungtr_64_ => CallEffects(; writes=[3, 6, 8], reads=[1, 2, 3, 4, 5, 7]),
    :cunmhr_64_ =>
        CallEffects(; writes=[10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13]),
    :cunmlq_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :cunmql_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :cunmqr_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :cunmrq_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :cunmrz_64_ => CallEffects(;
        writes=[7, 10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13]
    ),
    :cunmtr_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :dasum_64_ => CallEffects(; reads=[1, 2, 3]),
    :daxpy_64_ => CallEffects(; writes=[5], reads=[1, 2, 3, 4, 5, 6]),
    :dbdsdc_64_ =>
        CallEffects(; writes=[4, 5, 6, 8, 10, 11, 12, 13, 14], reads=[1, 2, 3, 4, 5, 7, 9]),
    :dbdsqr_64_ => CallEffects(;
        writes=[6, 7, 8, 10, 12, 14, 15],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13],
    ),
    :dcopy_64_ => CallEffects(; writes=[4], reads=[1, 2, 3, 5]),
    :dgbmv_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :dgbtrf_64_ => CallEffects(; writes=[5, 7, 8], reads=[1, 2, 3, 4, 5, 6]),
    :dgbtrs_64_ => CallEffects(; writes=[9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :dgebak_64_ => CallEffects(; writes=[8, 10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :dgebal_64_ => CallEffects(; writes=[3, 5, 6, 7, 8], reads=[1, 2, 3, 4]),
    :dgebrd_64_ => CallEffects(; writes=[3, 5, 6, 7, 8, 9, 11], reads=[1, 2, 3, 4, 10]),
    :dgecon_64_ => CallEffects(; writes=[6, 7, 8, 9], reads=[1, 2, 3, 4, 5]),
    :dgees_64_ => CallEffects(;
        writes=[5, 7, 8, 9, 10, 12, 14, 15], reads=[1, 2, 3, 4, 5, 6, 11, 13]
    ),
    :dgeev_64_ =>
        CallEffects(; writes=[4, 6, 7, 8, 10, 12, 14], reads=[1, 2, 3, 4, 5, 9, 11, 13]),
    :dgeevx_64_ => CallEffects(;
        writes=[6, 8, 9, 10, 12, 14, 15, 16, 17, 18, 19, 20, 22, 23],
        reads=[1, 2, 3, 4, 5, 6, 7, 11, 13, 21],
    ),
    :dgehrd_64_ => CallEffects(; writes=[4, 6, 7, 9], reads=[1, 2, 3, 4, 5, 8]),
    :dgelqf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :dgels_64_ => CallEffects(; writes=[5, 7, 9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 10]),
    :dgelsd_64_ =>
        CallEffects(; writes=[4, 6, 8, 10, 11, 13, 14], reads=[1, 2, 3, 4, 5, 6, 7, 9, 12]),
    :dgelsy_64_ =>
        CallEffects(; writes=[4, 6, 8, 10, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 12]),
    :dgemm_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :dgemmt_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :dgemqrt_64_ =>
        CallEffects(; writes=[11, 13, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :dgemv_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :dgeqlf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :dgeqp3_64_ => CallEffects(; writes=[3, 5, 6, 7, 9], reads=[1, 2, 3, 4, 5, 8]),
    :dgeqrf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :dgeqrt3_64_ => CallEffects(; writes=[3, 5, 7], reads=[1, 2, 3, 4, 6]),
    :dgeqrt_64_ => CallEffects(; writes=[4, 6, 8, 9], reads=[1, 2, 3, 4, 5, 7]),
    :dger_64_ => CallEffects(; writes=[8], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :dgerqf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :dgesdd_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11, 13, 14], reads=[1, 2, 3, 4, 5, 8, 10, 12]),
    :dgesv_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 6, 7]),
    :dgesvd_64_ =>
        CallEffects(; writes=[5, 7, 8, 10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 9, 11, 13]),
    :dgesvx_64_ => CallEffects(;
        writes=[5, 7, 9, 10, 11, 12, 13, 15, 17, 18, 19, 20, 21, 22],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 16],
    ),
    :dgetrf_64_ => CallEffects(; writes=[3, 5, 6], reads=[1, 2, 3, 4]),
    :dgetri_64_ => CallEffects(; writes=[2, 5, 7], reads=[1, 2, 3, 4, 6]),
    :dgetrs_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :dgges3_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 13, 14, 16, 18, 20, 21],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 17, 19],
    ),
    :dgges_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 13, 14, 16, 18, 20, 21],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 17, 19],
    ),
    :dggev3_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 11, 13, 15, 17], reads=[1, 2, 3, 4, 5, 6, 7, 12, 14, 16]
    ),
    :dggev_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 11, 13, 15, 17], reads=[1, 2, 3, 4, 5, 6, 7, 12, 14, 16]
    ),
    :dgglse_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 12]
    ),
    :dggsvd3_64_ => CallEffects(;
        writes=[7, 8, 9, 11, 13, 14, 15, 17, 19, 21, 23, 24],
        reads=[1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 16, 18, 20, 22],
    ),
    :dggsvd_64_ => CallEffects(;
        writes=[7, 8, 9, 11, 13, 14, 15, 17, 19, 21, 22, 23],
        reads=[1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 16, 18, 20],
    ),
    :dgtsv_64_ => CallEffects(; writes=[3, 4, 5, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :dgttrf_64_ => CallEffects(; writes=[2, 3, 4, 5, 6, 7], reads=[1, 2, 3, 4]),
    :dgttrs_64_ => CallEffects(; writes=[9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :dhseqr_64_ => CallEffects(;
        writes=[6, 8, 9, 10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 10, 11, 13]
    ),
    :dlacpy_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 7]),
    :dlaic1_64_ => CallEffects(; writes=[7, 8, 9], reads=[1, 2, 3, 4, 5, 6]),
    :dlarf_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :dlarfg_64_ => CallEffects(; writes=[2, 3, 5], reads=[1, 2, 3, 4]),
    :dnrm2_64_ => CallEffects(; reads=[1, 2, 3]),
    :dorghr_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :dorglq_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :dorgql_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :dorgqr_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :dorgrq_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :dorgtr_64_ => CallEffects(; writes=[3, 6, 8], reads=[1, 2, 3, 4, 5, 7]),
    :dormhr_64_ =>
        CallEffects(; writes=[10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13]),
    :dormlq_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :dormql_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :dormqr_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :dormrq_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :dormrz_64_ => CallEffects(;
        writes=[7, 10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13]
    ),
    :dormtr_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :dposv_64_ => CallEffects(; writes=[4, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :dpotrf_64_ => CallEffects(; writes=[3, 5], reads=[1, 2, 3, 4]),
    :dpotri_64_ => CallEffects(; writes=[3, 5], reads=[1, 2, 3, 4]),
    :dpotrs_64_ => CallEffects(; writes=[6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :dpstrf_64_ => CallEffects(; writes=[3, 5, 6, 8, 9], reads=[1, 2, 3, 4, 7]),
    :dptsv_64_ => CallEffects(; writes=[3, 4, 5, 7], reads=[1, 2, 3, 4, 5, 6]),
    :dpttrf_64_ => CallEffects(; writes=[2, 3, 4], reads=[1, 2, 3]),
    :dpttrs_64_ => CallEffects(; writes=[5, 7], reads=[1, 2, 3, 4, 5, 6]),
    :drot_64_ => CallEffects(; writes=[2, 4], reads=[1, 2, 3, 4, 5, 6, 7]),
    :dsbmv_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :dscal_64_ => CallEffects(; writes=[3], reads=[1, 2, 3, 4]),
    :dspmv_64_ => CallEffects(; writes=[8], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :dspr_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 6]),
    :dstebz_64_ => CallEffects(;
        writes=[11, 12, 13, 14, 15, 16, 17, 18], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    ),
    :dstegr_64_ => CallEffects(;
        writes=[4, 5, 11, 12, 13, 15, 16, 18, 20],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 14, 17, 19],
    ),
    :dstein_64_ =>
        CallEffects(; writes=[8, 10, 11, 12, 13], reads=[1, 2, 3, 4, 5, 6, 7, 9]),
    :dstev_64_ => CallEffects(; writes=[3, 4, 5, 7, 8], reads=[1, 2, 3, 4, 6]),
    :dsyconv_64_ => CallEffects(; writes=[4, 7, 8], reads=[1, 2, 3, 4, 5, 6]),
    :dsyconvf_rook_64_ => CallEffects(; writes=[4, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :dsyev_64_ => CallEffects(; writes=[4, 6, 7, 9], reads=[1, 2, 3, 4, 5, 8]),
    :dsyevd_64_ => CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 8, 10]),
    :dsyevr_64_ => CallEffects(;
        writes=[5, 12, 13, 14, 16, 17, 19, 21],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 15, 18, 20],
    ),
    :dsygvd_64_ =>
        CallEffects(; writes=[5, 7, 9, 10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 11, 13]),
    :dsymm_64_ => CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :dsymv_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :dsyr2k_64_ =>
        CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :dsyr_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 6, 7]),
    :dsyrk_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :dsysv_64_ => CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :dsysv_rook_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :dsytrd_64_ => CallEffects(; writes=[3, 5, 6, 7, 8, 10], reads=[1, 2, 3, 4, 9]),
    :dsytrf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :dsytrf_rook_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :dsytri_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :dsytri_rook_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :dsytrs_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :dsytrs_rook_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :dtgsen_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 13, 15, 17, 18, 19, 20, 21, 23, 25],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 13, 14, 15, 16, 22, 24],
    ),
    :dtrcon_64_ => CallEffects(; writes=[7, 8, 9, 10], reads=[1, 2, 3, 4, 5, 6]),
    :dtrevc_64_ => CallEffects(;
        writes=[3, 7, 9, 12, 13, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    ),
    :dtrexc_64_ =>
        CallEffects(; writes=[3, 5, 7, 8, 9, 10], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :dtrmm_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :dtrmv_64_ => CallEffects(; writes=[7], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :dtrrfs_64_ => CallEffects(;
        writes=[12, 13, 14, 15, 16], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    ),
    :dtrsen_64_ => CallEffects(;
        writes=[5, 7, 9, 10, 11, 12, 13, 14, 16, 18],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 15, 17],
    ),
    :dtrsm_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :dtrsv_64_ => CallEffects(; writes=[7], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :dtrsyl_64_ =>
        CallEffects(; writes=[10, 12, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :dtrtri_64_ => CallEffects(; writes=[4, 6], reads=[1, 2, 3, 4, 5]),
    :dtrtrs_64_ => CallEffects(; writes=[8, 10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :dtzrzf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :dzasum_64_ => CallEffects(; writes=[2], reads=[1, 2, 3]),
    :dznrm2_64_ => CallEffects(; reads=[1, 2, 3]),
    :icamax_64_ => CallEffects(; reads=[1, 2, 3]),
    :idamax_64_ => CallEffects(; reads=[1, 2, 3]),
    :ilaver_64_ => CallEffects(; writes=[1, 2, 3]),
    :isamax_64_ => CallEffects(; reads=[1, 2, 3]),
    :izamax_64_ => CallEffects(; reads=[1, 2, 3]),
    :sasum_64_ => CallEffects(; reads=[1, 2, 3]),
    :saxpy_64_ => CallEffects(; writes=[5], reads=[1, 2, 3, 4, 5, 6]),
    :sbdsdc_64_ =>
        CallEffects(; writes=[4, 5, 6, 8, 10, 11, 12, 13, 14], reads=[1, 2, 3, 4, 5, 7, 9]),
    :sbdsqr_64_ => CallEffects(;
        writes=[6, 7, 8, 10, 12, 14, 15],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13],
    ),
    :scasum_64_ => CallEffects(; writes=[2], reads=[1, 2, 3]),
    :scnrm2_64_ => CallEffects(; reads=[1, 2, 3]),
    :scopy_64_ => CallEffects(; writes=[4], reads=[1, 2, 3, 5]),
    :sgbmv_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :sgbtrf_64_ => CallEffects(; writes=[5, 7, 8], reads=[1, 2, 3, 4, 5, 6]),
    :sgbtrs_64_ => CallEffects(; writes=[9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :sgebak_64_ => CallEffects(; writes=[8, 10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :sgebal_64_ => CallEffects(; writes=[3, 5, 6, 7, 8], reads=[1, 2, 3, 4]),
    :sgebrd_64_ => CallEffects(; writes=[3, 5, 6, 7, 8, 9, 11], reads=[1, 2, 3, 4, 10]),
    :sgecon_64_ => CallEffects(; writes=[6, 7, 8, 9], reads=[1, 2, 3, 4, 5]),
    :sgees_64_ => CallEffects(;
        writes=[5, 7, 8, 9, 10, 12, 14, 15], reads=[1, 2, 3, 4, 5, 6, 11, 13]
    ),
    :sgeev_64_ =>
        CallEffects(; writes=[4, 6, 7, 8, 10, 12, 14], reads=[1, 2, 3, 4, 5, 9, 11, 13]),
    :sgeevx_64_ => CallEffects(;
        writes=[6, 8, 9, 10, 12, 14, 15, 16, 17, 18, 19, 20, 22, 23],
        reads=[1, 2, 3, 4, 5, 6, 7, 11, 13, 21],
    ),
    :sgehrd_64_ => CallEffects(; writes=[4, 6, 7, 9], reads=[1, 2, 3, 4, 5, 8]),
    :sgelqf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :sgels_64_ => CallEffects(; writes=[5, 7, 9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 10]),
    :sgelsd_64_ =>
        CallEffects(; writes=[4, 6, 8, 10, 11, 13, 14], reads=[1, 2, 3, 4, 5, 6, 7, 9, 12]),
    :sgelsy_64_ =>
        CallEffects(; writes=[4, 6, 8, 10, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 12]),
    :sgemm_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :sgemmt_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :sgemqrt_64_ =>
        CallEffects(; writes=[11, 13, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :sgemv_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :sgeqlf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :sgeqp3_64_ => CallEffects(; writes=[3, 5, 6, 7, 9], reads=[1, 2, 3, 4, 5, 8]),
    :sgeqrf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :sgeqrt3_64_ => CallEffects(; writes=[3, 5, 7], reads=[1, 2, 3, 4, 6]),
    :sgeqrt_64_ => CallEffects(; writes=[4, 6, 8, 9], reads=[1, 2, 3, 4, 5, 7]),
    :sger_64_ => CallEffects(; writes=[8], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :sgerqf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :sgesdd_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11, 13, 14], reads=[1, 2, 3, 4, 5, 8, 10, 12]),
    :sgesv_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 6, 7]),
    :sgesvd_64_ =>
        CallEffects(; writes=[5, 7, 8, 10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 9, 11, 13]),
    :sgesvx_64_ => CallEffects(;
        writes=[5, 7, 9, 10, 11, 12, 13, 15, 17, 18, 19, 20, 21, 22],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 16],
    ),
    :sgetrf_64_ => CallEffects(; writes=[3, 5, 6], reads=[1, 2, 3, 4]),
    :sgetri_64_ => CallEffects(; writes=[2, 5, 7], reads=[1, 2, 3, 4, 6]),
    :sgetrs_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :sgges3_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 13, 14, 16, 18, 20, 21],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 17, 19],
    ),
    :sgges_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 13, 14, 16, 18, 20, 21],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 17, 19],
    ),
    :sggev3_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 11, 13, 15, 17], reads=[1, 2, 3, 4, 5, 6, 7, 12, 14, 16]
    ),
    :sggev_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 11, 13, 15, 17], reads=[1, 2, 3, 4, 5, 6, 7, 12, 14, 16]
    ),
    :sgglse_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 12]
    ),
    :sggsvd3_64_ => CallEffects(;
        writes=[7, 8, 9, 11, 13, 14, 15, 17, 19, 21, 23, 24],
        reads=[1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 16, 18, 20, 22],
    ),
    :sggsvd_64_ => CallEffects(;
        writes=[7, 8, 9, 11, 13, 14, 15, 17, 19, 21, 22, 23],
        reads=[1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 16, 18, 20],
    ),
    :sgtsv_64_ => CallEffects(; writes=[3, 4, 5, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :sgttrf_64_ => CallEffects(; writes=[2, 3, 4, 5, 6, 7], reads=[1, 2, 3, 4]),
    :sgttrs_64_ => CallEffects(; writes=[9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :shseqr_64_ => CallEffects(;
        writes=[6, 8, 9, 10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 10, 11, 13]
    ),
    :slacpy_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 7]),
    :slaic1_64_ => CallEffects(; writes=[7, 8, 9], reads=[1, 2, 3, 4, 5, 6]),
    :slarf_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :slarfg_64_ => CallEffects(; writes=[2, 3, 5], reads=[1, 2, 3, 4]),
    :snrm2_64_ => CallEffects(; reads=[1, 2, 3]),
    :sorghr_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :sorglq_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :sorgql_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :sorgqr_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :sorgrq_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :sorgtr_64_ => CallEffects(; writes=[3, 6, 8], reads=[1, 2, 3, 4, 5, 7]),
    :sormhr_64_ =>
        CallEffects(; writes=[10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13]),
    :sormlq_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :sormql_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :sormqr_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :sormrq_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :sormrz_64_ => CallEffects(;
        writes=[7, 10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13]
    ),
    :sormtr_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :sposv_64_ => CallEffects(; writes=[4, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :spotrf_64_ => CallEffects(; writes=[3, 5], reads=[1, 2, 3, 4]),
    :spotri_64_ => CallEffects(; writes=[3, 5], reads=[1, 2, 3, 4]),
    :spotrs_64_ => CallEffects(; writes=[6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :spstrf_64_ => CallEffects(; writes=[3, 5, 6, 8, 9], reads=[1, 2, 3, 4, 7]),
    :sptsv_64_ => CallEffects(; writes=[3, 4, 5, 7], reads=[1, 2, 3, 4, 5, 6]),
    :spttrf_64_ => CallEffects(; writes=[2, 3, 4], reads=[1, 2, 3]),
    :spttrs_64_ => CallEffects(; writes=[5, 7], reads=[1, 2, 3, 4, 5, 6]),
    :srot_64_ => CallEffects(; writes=[2, 4], reads=[1, 2, 3, 4, 5, 6, 7]),
    :ssbmv_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :sscal_64_ => CallEffects(; writes=[3], reads=[1, 2, 3, 4]),
    :sspmv_64_ => CallEffects(; writes=[8], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :sspr_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 6]),
    :sstebz_64_ => CallEffects(;
        writes=[11, 12, 13, 14, 15, 16, 17, 18], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    ),
    :sstegr_64_ => CallEffects(;
        writes=[4, 5, 11, 12, 13, 15, 16, 18, 20],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 14, 17, 19],
    ),
    :sstein_64_ =>
        CallEffects(; writes=[8, 10, 11, 12, 13], reads=[1, 2, 3, 4, 5, 6, 7, 9]),
    :sstev_64_ => CallEffects(; writes=[3, 4, 5, 7, 8], reads=[1, 2, 3, 4, 6]),
    :ssyconv_64_ => CallEffects(; writes=[4, 7, 8], reads=[1, 2, 3, 4, 5, 6]),
    :ssyconvf_rook_64_ => CallEffects(; writes=[4, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :ssyev_64_ => CallEffects(; writes=[4, 6, 7, 9], reads=[1, 2, 3, 4, 5, 8]),
    :ssyevd_64_ => CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 8, 10]),
    :ssyevr_64_ => CallEffects(;
        writes=[5, 12, 13, 14, 16, 17, 19, 21],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 15, 18, 20],
    ),
    :ssygvd_64_ =>
        CallEffects(; writes=[5, 7, 9, 10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 11, 13]),
    :ssymm_64_ => CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :ssymv_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :ssyr2k_64_ =>
        CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :ssyr_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 6, 7]),
    :ssyrk_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :ssysv_64_ => CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :ssysv_rook_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :ssytrd_64_ => CallEffects(; writes=[3, 5, 6, 7, 8, 10], reads=[1, 2, 3, 4, 9]),
    :ssytrf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :ssytrf_rook_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :ssytri_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :ssytri_rook_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :ssytrs_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :ssytrs_rook_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :stgsen_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 13, 15, 17, 18, 19, 20, 21, 23, 25],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 13, 14, 15, 16, 22, 24],
    ),
    :strcon_64_ => CallEffects(; writes=[7, 8, 9, 10], reads=[1, 2, 3, 4, 5, 6]),
    :strevc_64_ => CallEffects(;
        writes=[3, 7, 9, 12, 13, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    ),
    :strexc_64_ =>
        CallEffects(; writes=[3, 5, 7, 8, 9, 10], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :strmm_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :strmv_64_ => CallEffects(; writes=[7], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :strrfs_64_ => CallEffects(;
        writes=[12, 13, 14, 15, 16], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    ),
    :strsen_64_ => CallEffects(;
        writes=[5, 7, 9, 10, 11, 12, 13, 14, 16, 18],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 15, 17],
    ),
    :strsm_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :strsv_64_ => CallEffects(; writes=[7], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :strsyl_64_ =>
        CallEffects(; writes=[10, 12, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :strtri_64_ => CallEffects(; writes=[4, 6], reads=[1, 2, 3, 4, 5]),
    :strtrs_64_ => CallEffects(; writes=[8, 10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :stzrzf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :zaxpy_64_ => CallEffects(; writes=[5], reads=[1, 2, 3, 4, 5, 6]),
    :zbdsqr_64_ => CallEffects(;
        writes=[6, 7, 8, 10, 12, 14, 15],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13],
    ),
    :zcopy_64_ => CallEffects(; writes=[4], reads=[1, 2, 3, 5]),
    :zdrot_64_ => CallEffects(; writes=[2, 4], reads=[1, 2, 3, 4, 5, 6, 7]),
    :zgbmv_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :zgbtrf_64_ => CallEffects(; writes=[5, 7, 8], reads=[1, 2, 3, 4, 5, 6]),
    :zgbtrs_64_ => CallEffects(; writes=[9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :zgebak_64_ => CallEffects(; writes=[8, 10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :zgebal_64_ => CallEffects(; writes=[3, 5, 6, 7, 8], reads=[1, 2, 3, 4]),
    :zgebrd_64_ => CallEffects(; writes=[3, 5, 6, 7, 8, 9, 11], reads=[1, 2, 3, 4, 10]),
    :zgecon_64_ => CallEffects(; writes=[6, 7, 8, 9], reads=[1, 2, 3, 4, 5]),
    :zgees_64_ => CallEffects(;
        writes=[5, 7, 8, 9, 11, 13, 14, 15], reads=[1, 2, 3, 4, 5, 6, 10, 12]
    ),
    :zgeev_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11, 13, 14], reads=[1, 2, 3, 4, 5, 8, 10, 12]),
    :zgeevx_64_ => CallEffects(;
        writes=[6, 8, 9, 11, 13, 14, 15, 16, 17, 18, 19, 21, 22],
        reads=[1, 2, 3, 4, 5, 6, 7, 10, 12, 20],
    ),
    :zgehrd_64_ => CallEffects(; writes=[4, 6, 7, 9], reads=[1, 2, 3, 4, 5, 8]),
    :zgelqf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :zgels_64_ => CallEffects(; writes=[5, 7, 9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 10]),
    :zgelsd_64_ => CallEffects(;
        writes=[4, 6, 8, 10, 11, 13, 14, 15], reads=[1, 2, 3, 4, 5, 6, 7, 9, 12]
    ),
    :zgelsy_64_ => CallEffects(;
        writes=[4, 6, 8, 10, 11, 13, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 12]
    ),
    :zgemm_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :zgemmt_64_ =>
        CallEffects(; writes=[12], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
    :zgemqrt_64_ =>
        CallEffects(; writes=[11, 13, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :zgemv_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :zgeqlf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :zgeqp3_64_ => CallEffects(; writes=[3, 5, 6, 7, 9, 10], reads=[1, 2, 3, 4, 5, 8]),
    :zgeqrf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :zgeqrt3_64_ => CallEffects(; writes=[3, 5, 7], reads=[1, 2, 3, 4, 6]),
    :zgeqrt_64_ => CallEffects(; writes=[4, 6, 8, 9], reads=[1, 2, 3, 4, 5, 7]),
    :zgerc_64_ => CallEffects(; writes=[8], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :zgerqf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :zgeru_64_ => CallEffects(; writes=[8], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :zgesdd_64_ => CallEffects(;
        writes=[4, 6, 7, 9, 11, 13, 14, 15], reads=[1, 2, 3, 4, 5, 8, 10, 12]
    ),
    :zgesv_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 6, 7]),
    :zgesvd_64_ => CallEffects(;
        writes=[5, 7, 8, 10, 12, 14, 15], reads=[1, 2, 3, 4, 5, 6, 9, 11, 13]
    ),
    :zgesvx_64_ => CallEffects(;
        writes=[5, 7, 9, 10, 11, 12, 13, 15, 17, 18, 19, 20, 21, 22],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 16],
    ),
    :zgetrf_64_ => CallEffects(; writes=[3, 5, 6], reads=[1, 2, 3, 4]),
    :zgetri_64_ => CallEffects(; writes=[2, 5, 7], reads=[1, 2, 3, 4, 6]),
    :zgetrs_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :zgges3_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 13, 15, 17, 19, 20, 21],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 14, 16, 18],
    ),
    :zgges_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 13, 15, 17, 19, 20, 21],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 14, 16, 18],
    ),
    :zggev3_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 12, 14, 16, 17], reads=[1, 2, 3, 4, 5, 6, 7, 11, 13, 15]
    ),
    :zggev_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 12, 14, 16, 17], reads=[1, 2, 3, 4, 5, 6, 7, 11, 13, 15]
    ),
    :zgglse_64_ => CallEffects(;
        writes=[4, 6, 8, 9, 10, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 12]
    ),
    :zggsvd3_64_ => CallEffects(;
        writes=[7, 8, 9, 11, 13, 14, 15, 17, 19, 21, 23, 24, 25],
        reads=[1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 16, 18, 20, 22],
    ),
    :zggsvd_64_ => CallEffects(;
        writes=[7, 8, 9, 11, 13, 14, 15, 17, 19, 21, 22, 23, 24],
        reads=[1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 16, 18, 20],
    ),
    :zgtsv_64_ => CallEffects(; writes=[3, 4, 5, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :zgttrf_64_ => CallEffects(; writes=[2, 3, 4, 5, 6, 7], reads=[1, 2, 3, 4]),
    :zgttrs_64_ => CallEffects(; writes=[9, 11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :zhbmv_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :zheev_64_ => CallEffects(; writes=[4, 6, 7, 9, 10], reads=[1, 2, 3, 4, 5, 8]),
    :zheevd_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11, 13], reads=[1, 2, 3, 4, 5, 8, 10, 12]),
    :zheevr_64_ => CallEffects(;
        writes=[5, 12, 13, 14, 16, 17, 19, 21, 23],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 15, 18, 20, 22],
    ),
    :zhegvd_64_ => CallEffects(;
        writes=[5, 7, 9, 10, 12, 14, 16], reads=[1, 2, 3, 4, 5, 6, 7, 8, 11, 13, 15]
    ),
    :zhemm_64_ => CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :zhemv_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :zher2k_64_ =>
        CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :zher_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 6, 7]),
    :zherk_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :zhesv_64_ => CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :zhesv_rook_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :zhetrd_64_ => CallEffects(; writes=[3, 5, 6, 7, 8, 10], reads=[1, 2, 3, 4, 9]),
    :zhetrf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :zhetrf_rook_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :zhetri_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :zhetri_rook_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :zhetrs_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :zhetrs_rook_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :zhpmv_64_ => CallEffects(; writes=[8], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :zhseqr_64_ =>
        CallEffects(; writes=[6, 8, 9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 9, 10, 12]),
    :zlacpy_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 7]),
    :zlaic1_64_ => CallEffects(; writes=[7, 8, 9], reads=[1, 2, 3, 4, 5, 6]),
    :zlarf_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :zlarfg_64_ => CallEffects(; writes=[2, 3, 5], reads=[1, 2, 3, 4]),
    :zposv_64_ => CallEffects(; writes=[4, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :zpotrf_64_ => CallEffects(; writes=[3, 5], reads=[1, 2, 3, 4]),
    :zpotri_64_ => CallEffects(; writes=[3, 5], reads=[1, 2, 3, 4]),
    :zpotrs_64_ => CallEffects(; writes=[6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :zpstrf_64_ => CallEffects(; writes=[3, 5, 6, 8, 9], reads=[1, 2, 3, 4, 7]),
    :zptsv_64_ => CallEffects(; writes=[3, 4, 5, 7], reads=[1, 2, 3, 4, 5, 6]),
    :zpttrf_64_ => CallEffects(; writes=[2, 3, 4], reads=[1, 2, 3]),
    :zpttrs_64_ => CallEffects(; writes=[6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :zrot_64_ => CallEffects(; writes=[2, 4], reads=[1, 2, 3, 4, 5, 6, 7]),
    :zscal_64_ => CallEffects(; writes=[3], reads=[1, 2, 3, 4]),
    :zsyconv_64_ => CallEffects(; writes=[4, 7, 8], reads=[1, 2, 3, 4, 5, 6]),
    :zsyconvf_rook_64_ => CallEffects(; writes=[4, 6, 8], reads=[1, 2, 3, 4, 5, 6, 7]),
    :zsymm_64_ => CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :zsymv_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :zsyr2k_64_ =>
        CallEffects(; writes=[11], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
    :zsyr_64_ => CallEffects(; writes=[6], reads=[1, 2, 3, 4, 5, 6, 7]),
    :zsyrk_64_ => CallEffects(; writes=[9], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    :zsysv_64_ => CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :zsysv_rook_64_ =>
        CallEffects(; writes=[4, 6, 7, 9, 11], reads=[1, 2, 3, 4, 5, 7, 8, 10]),
    :zsytrf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :zsytrf_rook_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :zsytri_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :zsytri_rook_64_ => CallEffects(; writes=[3, 6, 7], reads=[1, 2, 3, 4, 5]),
    :zsytrs_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :zsytrs_rook_64_ => CallEffects(; writes=[7, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :ztgsen_64_ => CallEffects(;
        writes=[6, 8, 10, 11, 12, 14, 16, 17, 18, 19, 20, 22, 24],
        reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 12, 13, 14, 15, 21, 23],
    ),
    :ztrcon_64_ => CallEffects(; writes=[7, 8, 9, 10], reads=[1, 2, 3, 4, 5, 6]),
    :ztrevc_64_ => CallEffects(;
        writes=[5, 7, 9, 12, 13, 14, 15], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    ),
    :ztrexc_64_ => CallEffects(; writes=[3, 5, 9], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :ztrmm_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :ztrmv_64_ => CallEffects(; writes=[7], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :ztrrfs_64_ => CallEffects(;
        writes=[12, 13, 14, 15, 16], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    ),
    :ztrsen_64_ => CallEffects(;
        writes=[5, 7, 9, 10, 11, 12, 13, 15], reads=[1, 2, 3, 4, 5, 6, 7, 8, 14]
    ),
    :ztrsm_64_ => CallEffects(; writes=[10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :ztrsv_64_ => CallEffects(; writes=[7], reads=[1, 2, 3, 4, 5, 6, 7, 8]),
    :ztrsyl_64_ =>
        CallEffects(; writes=[10, 12, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
    :ztrtri_64_ => CallEffects(; writes=[4, 6], reads=[1, 2, 3, 4, 5]),
    :ztrtrs_64_ => CallEffects(; writes=[8, 10], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9]),
    :ztzrzf_64_ => CallEffects(; writes=[3, 5, 6, 8], reads=[1, 2, 3, 4, 7]),
    :zunghr_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :zunglq_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :zungql_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :zungqr_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :zungrq_64_ => CallEffects(; writes=[4, 7, 9], reads=[1, 2, 3, 4, 5, 6, 8]),
    :zungtr_64_ => CallEffects(; writes=[3, 6, 8], reads=[1, 2, 3, 4, 5, 7]),
    :zunmhr_64_ =>
        CallEffects(; writes=[10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13]),
    :zunmlq_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :zunmql_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :zunmqr_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :zunmrq_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
    :zunmrz_64_ => CallEffects(;
        writes=[7, 10, 12, 14], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13]
    ),
    :zunmtr_64_ =>
        CallEffects(; writes=[9, 11, 13], reads=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12]),
)
