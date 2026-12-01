// Metal's scalar and vector types for host C++ (clang's ext_vector_type), shared by the stub metal_stdlib (the type
// check) and the CPU-thread runner (cpu/metal_stdlib). ext_vector_type has no C++ constructor syntax, so the emitted
// float4(...), uint2(...) and packed_*(...) constructors go through function-like macros: in emitted code a type use of
// float4 and the like is never followed by a parenthesis.
#pragma once
namespace metal {
typedef unsigned int uint;
typedef unsigned long ulong;
typedef unsigned short ushort;
typedef unsigned char uchar;
typedef _Float16 half;
typedef __bf16 bfloat;
typedef char char4 __attribute__((ext_vector_type(4)));
typedef uchar uchar4 __attribute__((ext_vector_type(4)));
typedef int int2 __attribute__((ext_vector_type(2)));
typedef int int4 __attribute__((ext_vector_type(4)));
typedef uint uint2 __attribute__((ext_vector_type(2)));
typedef uint uint3 __attribute__((ext_vector_type(3)));
typedef uint uint4 __attribute__((ext_vector_type(4)));
typedef ulong ulong2 __attribute__((ext_vector_type(2)));
typedef half half2 __attribute__((ext_vector_type(2)));
typedef float float2 __attribute__((ext_vector_type(2)));
typedef float float4 __attribute__((ext_vector_type(4)));
typedef float packed_float4 __attribute__((ext_vector_type(4))) __attribute__((aligned(4)));
typedef uint packed_uint4 __attribute__((ext_vector_type(4))) __attribute__((aligned(4)));
typedef uint packed_uint2 __attribute__((ext_vector_type(2))) __attribute__((aligned(4)));
static inline float4 abla_f4_make(float v) { return (float4){v, v, v, v}; }
static inline float4 abla_f4_make(float a, float b, float c, float d) { return (float4){a, b, c, d}; }
static inline float4 abla_f4_make(packed_float4 v) { return (float4){v[0], v[1], v[2], v[3]}; }
static inline float2 abla_f2_make(float v) { return (float2){v, v}; }
static inline float2 abla_f2_make(float a, float b) { return (float2){a, b}; }
static inline uint2 abla_u2_make(uint v) { return (uint2){v, v}; }
static inline uint2 abla_u2_make(uint a, uint b) { return (uint2){a, b}; }
static inline uint2 abla_u2_make(packed_uint2 v) { return (uint2){v[0], v[1]}; }
static inline uint4 abla_u4_make(uint v) { return (uint4){v, v, v, v}; }
static inline uint4 abla_u4_make(uint a, uint b, uint c, uint d) { return (uint4){a, b, c, d}; }
static inline uint4 abla_u4_make(packed_uint4 v) { return (uint4){v[0], v[1], v[2], v[3]}; }
static inline ulong2 abla_ul2_make(ulong v) { return (ulong2){v, v}; }
static inline ulong2 abla_ul2_make(ulong a, ulong b) { return (ulong2){a, b}; }
static inline packed_float4 abla_pf4_make(float4 v) { return (packed_float4){v[0], v[1], v[2], v[3]}; }
static inline packed_uint4 abla_pu4_make(uint4 v) { return (packed_uint4){v[0], v[1], v[2], v[3]}; }
static inline packed_uint2 abla_pu2_make(uint2 v) { return (packed_uint2){v[0], v[1]}; }
}
#define float4(...) abla_f4_make(__VA_ARGS__)
#define float2(...) abla_f2_make(__VA_ARGS__)
#define uint2(...) abla_u2_make(__VA_ARGS__)
#define uint4(...) abla_u4_make(__VA_ARGS__)
#define ulong2(...) abla_ul2_make(__VA_ARGS__)
#define packed_float4(...) abla_pf4_make(__VA_ARGS__)
#define packed_uint4(...) abla_pu4_make(__VA_ARGS__)
#define packed_uint2(...) abla_pu2_make(__VA_ARGS__)
