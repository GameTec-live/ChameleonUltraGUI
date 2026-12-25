#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <ctype.h>

#include "parity.h"
#include "crapto1.h"
#include "mfkey.h"
#include "recovery.h"

#if WIN32
#include "windows.h"
#define MIN(a, b) ((a) < (b) ? (a) : (b))
#else
#include "unistd.h"
#include <sys/param.h>
#endif

#include "hardnested.h"

#include "recovery_cancel.h"

// Use platform atomics: cancellation can arrive while native workers are active.
#if WIN32
static volatile LONG recovery_cancelled = 0;
FFI_PLUGIN_EXPORT void recovery_set_cancelled(int cancelled) {
  InterlockedExchange(&recovery_cancelled, cancelled);
}
int recovery_is_cancelled(void) {
  return InterlockedCompareExchange(&recovery_cancelled, 0, 0);
}
#else
static int recovery_cancelled = 0;
FFI_PLUGIN_EXPORT void recovery_set_cancelled(int cancelled) {
  __atomic_store_n(&recovery_cancelled, cancelled, __ATOMIC_RELAXED);
}
int recovery_is_cancelled(void) {
  return __atomic_load_n(&recovery_cancelled, __ATOMIC_RELAXED);
}
#endif

// Release a key list returned by one of the solvers below.
FFI_PLUGIN_EXPORT void recovery_free(uint64_t *keys) { free(keys); }

#define MEM_CHUNK 10000
#define TRY_KEYS 50

typedef struct
{
  uint32_t nt;
  uint32_t nr;
  uint32_t ar;

  uint64_t par_list;
  uint64_t ks_list;
} DarksideParam;

typedef struct
{
  uint32_t ntp;
  uint32_t ks1;
} NtpKs1;

typedef struct
{
  NtpKs1 *pNK;
  uint32_t authuid;

  uint64_t *keys;
  uint32_t keyCount;

  uint32_t startPos;
  uint32_t endPos;
} RecPar;

#define KEY_SPACE_SIZE (1 << 18)

FFI_PLUGIN_EXPORT uint64_t hardnested(HardNested *data)
{
  uint64_t foundkey = 0;
  mfnestedhard(0, 0, NULL, 0, 0, NULL, false, false, false, &foundkey, data->nonces, data->length);
  return foundkey;
}

FFI_PLUGIN_EXPORT uint64_t *darkside(Darkside *data, uint32_t *outputKeyCount)
{
  uint32_t uid = data->uid;
  uint32_t count = 0, i = 0;
  uint64_t keycount = 0;
  uint64_t *keylist = NULL, *last_keylist = NULL;
  DarksideParam *dps = calloc(1, sizeof(DarksideParam) * data->count);
  uint64_t *keys = (uint64_t *)calloc(1, KEY_SPACE_SIZE * sizeof(uint64_t));
  bool no_key_recover = true;

  for (count = 0; count < data->count; count++)
  {
    dps[count].nt = data->items[count].nt1;
    dps[count].ks_list = data->items[count].ks1;
    dps[count].par_list = data->items[count].par;
    dps[count].nr = data->items[count].nr;
    dps[count].ar = data->items[count].ar;
  }

  for (i = 0; i < count && *outputKeyCount == 0 && !recovery_is_cancelled(); i++)
  {
    uint32_t nt = dps[i].nt;
    uint32_t nr = dps[i].nr;
    uint32_t ar = dps[i].ar;
    uint64_t par_list = dps[i].par_list;
    uint64_t ks_list = dps[i].ks_list;

    keycount = nonce2key(uid, nt, nr, ar, par_list, ks_list, &keylist);

    if (keycount == 0)
    {
      continue;
    }

    // only parity zero attack
    if (par_list == 0)
    {
      qsort(keylist, keycount, sizeof(*keylist), compare_uint64);
      keycount = intersection(last_keylist, keylist);
      if (keycount == 0)
      {
        free(last_keylist);
        last_keylist = keylist;
        continue;
      }
    }

    if (keycount > 0)
    {
      no_key_recover = false;
      *outputKeyCount = keycount;
      for (i = 0; i < *outputKeyCount; i++)
      {
        if (par_list == 0)
        {
          keys[i] = last_keylist[i];
        }
        else
        {
          keys[i] = keylist[i];
        }
      }

      return keys;
    }

    if (last_keylist == keylist && last_keylist != NULL)
    {
      free(keylist);
    }
    else
    {
      if (last_keylist)
      {
        free(last_keylist);
      }
      if (keylist)
      {
        free(keylist);
      }
    }
    free(dps);
  }

  return malloc(8);
}

int uint64_compare(const void *a, const void *b)
{
  return (*(uint64_t *)a > *(uint64_t *)b) - (*(uint64_t *)a < *(uint64_t *)b);
}

// Byte radix sorting avoids comparison callbacks for large candidate lists.
// Sort all 64 bits, so this helper also handles non-key uint64_t values.
static void sort_keys(uint64_t *keys, uint32_t size)
{
  uint64_t *scratch = size >= 1024 ? malloc((size_t)size * sizeof(*scratch)) : NULL;
  if (!scratch) { qsort(keys, size, sizeof(*keys), uint64_compare); return; }
  uint64_t *src = keys, *dst = scratch;
  for (unsigned shift = 0; shift < 64; shift += 8) {
    size_t offsets[256] = {0};
    for (uint32_t i = 0; i < size; ++i) ++offsets[(src[i] >> shift) & 255];
    size_t total = 0;
    for (unsigned b = 0; b < 256; ++b) {
      size_t count = offsets[b]; offsets[b] = total; total += count;
    }
    for (uint32_t i = 0; i < size; ++i) dst[offsets[(src[i] >> shift) & 255]++] = src[i];
    uint64_t *tmp = src; src = dst; dst = tmp;
  }
  free(scratch);
}

uint64_t *most_frequent_uint64(uint64_t *keys, uint32_t size, uint32_t *outputKeyCount)
{
  *outputKeyCount = 0;
  if (!size) return NULL;
  uint64_t i, maxFreq = 1, currentFreq = 1, currentItem = keys[0];
  uint64_t *output = calloc(size, sizeof(uint64_t));
  if (!output) return NULL;
  sort_keys(keys, size);

  for (i = 1; i < size; i++)
  {
    if (keys[i] == keys[i - 1])
    {
      currentFreq++;
    }
    else
    {
      if (currentFreq > maxFreq)
      {
        maxFreq = currentFreq;
      }
      currentFreq = 1;
    }
  }
  if (currentFreq > maxFreq)
  {
    maxFreq = currentFreq;
  }

  currentItem = keys[0];
  currentFreq = 1;
  for (i = 1; i <= size; i++)
  {
    if (i < size && keys[i] == keys[i - 1])
    {
      currentFreq++;
    }
    else
    {
      if (currentFreq == maxFreq)
      {
        output[*outputKeyCount] = currentItem;
        *outputKeyCount += 1;
      }
      if (i < size)
      {
        currentItem = keys[i];
        currentFreq = 1;
      }
    }
  }

  return output;
}

static int bin_to_uint8_arr(uint32_t bin_val, uint8_t bit_arr[], uint8_t arr_size)
{
  uint32_t temp = bin_val;

  for (int i = 0; i < arr_size; i++)
  {
    bit_arr[i] = 0;
  }

  for (int i = arr_size - 1; i >= 0 && temp > 0; i--)
  {
    uint8_t digit = temp % 10;
    bit_arr[i] = digit;
    temp /= 10;
  }

  return 0;
}

FFI_PLUGIN_EXPORT uint64_t *static_encrypted_nested(StaticEncryptedNested *data, uint32_t *outputKeyCount)
{
  uint64_t authuid = data->uid;
  uint32_t nt = data->nt;
  uint32_t nt_enc = data->nt_enc;

  uint8_t nt_par_err_arr[4];
  bin_to_uint8_arr(data->nt_par_enc, nt_par_err_arr, 4);

  uint8_t nt_par_enc = ((nt_par_err_arr[0] ^ oddparity8((nt_enc >> 24) & 0xFF)) << 3) |
                       ((nt_par_err_arr[1] ^ oddparity8((nt_enc >> 16) & 0xFF)) << 2) |
                       ((nt_par_err_arr[2] ^ oddparity8((nt_enc >> 8) & 0xFF)) << 1) |
                       ((nt_par_err_arr[3] ^ oddparity8((nt_enc >> 0) & 0xFF)) << 0);

  uint64_t *result_keys = (uint64_t *)calloc(1, KEY_SPACE_SIZE * sizeof(uint64_t));

  struct Crypto1State *revstate, *revstate_start = NULL;
  uint64_t lfsr = 0;
  uint32_t ks1 = nt ^ nt_enc;

  revstate = lfsr_recovery32(ks1, nt ^ authuid);
  revstate_start = revstate;
  if (!revstate || !result_keys) { free(revstate); free(result_keys); return NULL; }

  while ((revstate->odd != 0x0) || (revstate->even != 0x0))
  {
    // Recovery states are already immediately after the nonce. The next
    // filter bit is the keystream for its last parity bit: no replay needed.
    if (oddparity8(nt & 0xFF) == ((nt_par_enc & 1) ^ crypto1_filter(revstate->odd)))
    {
      lfsr = crypto1_rollback_key(revstate, nt ^ authuid);
      result_keys[(*outputKeyCount)++] = lfsr;
      if (*outputKeyCount == KEY_SPACE_SIZE)
      {
        fprintf(stderr, "No space left on result_keys, abort! Increase KEY_SPACE_SIZE\n");
        break;
      }
    }
    revstate++;
  }

  crypto1_destroy(revstate_start);
  revstate_start = NULL;
  return result_keys;
}

// Recover every candidate, growing geometrically instead of repeatedly copying
// the entire list in fixed-size chunks. The caller consumes only keyCount items.
static void nested_recover(RecPar *rp)
{
  uint32_t capacity = 0;
  rp->keyCount = 0;
  rp->keys = NULL;

  for (uint32_t i = rp->startPos; i < rp->endPos && !recovery_is_cancelled(); ++i)
  {
    uint32_t input = rp->pNK[i].ntp ^ rp->authuid;
    struct Crypto1State *states = lfsr_recovery32(rp->pNK[i].ks1, input);
    if (!states) goto failed;
    for (struct Crypto1State *state = states; state->odd | state->even; ++state)
    {
      if (rp->keyCount == capacity)
      {
        uint32_t next = capacity ? capacity * 2 : MEM_CHUNK;
        void *keys = realloc(rp->keys, (size_t)next * sizeof(*rp->keys));
        if (!keys) { free(states); goto failed; }
        rp->keys = keys;
        capacity = next;
      }
      rp->keys[rp->keyCount++] = crypto1_rollback_key(state, input);
    }
    free(states);
  }
  return;

failed:
  free(rp->keys);
  rp->keys = NULL;
  rp->keyCount = 0;
}

// Check the three captured parity relations for a nonce hypothesis.
static uint8_t valid_nonce(uint32_t Nt, uint32_t NtEnc, uint32_t Ks1, uint8_t *parity)
{
  return (
             (oddparity8((Nt >> 24) & 0xFF) == ((parity[0]) ^ oddparity8((NtEnc >> 24) & 0xFF) ^ BIT(Ks1, 16))) &&
             (oddparity8((Nt >> 16) & 0xFF) == ((parity[1]) ^ oddparity8((NtEnc >> 16) & 0xFF) ^ BIT(Ks1, 8))) &&
             (oddparity8((Nt >> 8) & 0xFF) == ((parity[2]) ^ oddparity8((NtEnc >> 8) & 0xFF) ^ BIT(Ks1, 0))))
             ? 1
             : 0;
}

FFI_PLUGIN_EXPORT uint64_t *nested(Nested *data, uint32_t *outputKeyCount)
{
  *outputKeyCount = 0;
  // Repeated ciphertext provides no independent constraint on the key.
  if (data->nt0_enc == data->nt1_enc) return NULL;

  NtpKs1 pNK[2][29];
  uint32_t counts[2] = {0};
  uint32_t i, m;
  uint32_t nt1, nt2, nttest, ks1;
  uint8_t par_int;
  uint8_t par_arr[3] = {0x00};

  uint32_t authuid = data->uid;
  // Weak nonces repeat every 65535 clocks; wrap the window at either end.
  uint32_t start = (data->dist % 65535 + 65535 - 14) % 65535;

  // process all args.
  for (i = 0; i < 2; i++)
  {
    if (i == 0)
    {
      nt1 = data->nt0;
      nt2 = data->nt0_enc;
      par_int = data->par0;
    }
    else
    {
      nt1 = data->nt1;
      nt2 = data->nt1_enc;
      par_int = data->par1;
    }

    for (m = 0; m < 3; m++)
    {
      par_arr[m] = (par_int >> m) & 0x01;
    }
    // Try to recover the keystream1
    nttest = prng_successor(nt1, start);
    for (m = 0; m < 29; m++)
    {
      ks1 = nt2 ^ nttest;
      if (valid_nonce(nttest, nt2, ks1, par_arr))
      {
        pNK[i][counts[i]++] = (NtpKs1){.ntp = nttest, .ks1 = ks1};
      }
      nttest = prng_successor(nttest, 1);
    }
  }

  if (!counts[0] || !counts[1]) return NULL;

  RecPar captures[2] = {
      {.pNK = pNK[0], .authuid = authuid, .endPos = counts[0]},
      {.pNK = pNK[1], .authuid = authuid, .endPos = counts[1]},
  };
  for (i = 0; i < 2; ++i)
  {
    nested_recover(&captures[i]);
    if (!captures[i].keyCount || recovery_is_cancelled()) goto failed;
    sort_keys(captures[i].keys, captures[i].keyCount);
  }

  // A key must explain BOTH captures. Frequency ranking can return hundreds
  // of thousands of singletons, or duplicates from just one capture, when
  // the measured nonce distance does not match the card's actual timing.
  uint32_t a = 0, b = 0, count = 0;
  uint64_t *keys = captures[0].keys;
  while (a < captures[0].keyCount && b < captures[1].keyCount)
  {
    uint64_t left = keys[a], right = captures[1].keys[b];
    if (left < right) ++a;
    else if (left > right) ++b;
    else
    {
      if (!count || keys[count - 1] != left) keys[count++] = left;
      ++a;
      ++b;
    }
  }
  free(captures[1].keys);
  if (!count) { free(keys); return NULL; }
  *outputKeyCount = count;
  return keys;

failed:
  free(captures[0].keys);
  free(captures[1].keys);
  return NULL;
}

// Gen-1 advances 160 clocks per authentication. Gen-2 variants can advance
// 160 or 161: both the target authentication and the extra known-key
// authentication before the second capture must be accounted for. Validate
// each candidate against the second capture instead of ranking singletons.
FFI_PLUGIN_EXPORT uint64_t *static_nested(StaticNested *data, uint32_t *outputKeyCount)
{
  *outputKeyCount = 0;
  uint32_t max_step;
  if (data->nt0 == 0x01200145) max_step = 160;
  else if (data->nt0 == 0x009080A2) max_step = 161;
  else return NULL;
  if (data->nt1 != data->nt0 ||
      (data->key_type != 0x60 && data->key_type != 0x61)) return NULL;

  uint64_t *keys = NULL;
  uint32_t count = 0, capacity = 0;
  for (uint32_t first = 160; first <= max_step; ++first)
  {
    if (recovery_is_cancelled()) goto failed;
    uint32_t nt0 = prng_successor(data->nt0, first);
    uint32_t input = nt0 ^ data->uid;
    struct Crypto1State *states = lfsr_recovery32(data->nt0_enc ^ nt0, input);
    if (!states) goto failed;

    uint32_t nt1[2];
    for (uint32_t step = 160; step <= max_step; ++step)
      nt1[step - 160] = prng_successor(data->nt1, first + step);

    for (struct Crypto1State *state = states; state->odd | state->even; ++state)
    {
      if (recovery_is_cancelled()) { free(states); goto failed; }
      uint64_t key = crypto1_rollback_key(state, input);
      for (uint32_t step = 160; step <= max_step; ++step)
      {
        struct Crypto1State probe;
        crypto1_init(&probe, key);
        uint32_t nonce = nt1[step - 160];
        if ((nonce ^ crypto1_word(&probe, nonce ^ data->uid, 0)) != data->nt1_enc)
          continue;

        if (count == capacity)
        {
          uint32_t next = capacity ? capacity * 2 : 8;
          void *tmp = realloc(keys, (size_t)next * sizeof(*keys));
          if (!tmp) { free(states); goto failed; }
          keys = tmp;
          capacity = next;
        }
        keys[count++] = key;
        break;
      }
    }
    free(states);
  }

  // A key may satisfy more than one timing hypothesis; authenticate it once.
  if (count)
  {
    sort_keys(keys, count);
    uint32_t unique = 1;
    for (uint32_t i = 1; i < count; ++i)
      if (keys[i] != keys[unique - 1]) keys[unique++] = keys[i];
    *outputKeyCount = unique;
  }
  return keys;

failed:
  free(keys);
  return NULL;
}

FFI_PLUGIN_EXPORT uint64_t mfkey32(Mfkey32 *data)
{
  struct Crypto1State *s, *t;
  uint64_t key; // recovered key
  uint64_t ks2;

  // Generate lfsr successors of the tag challenge
  uint32_t p64 = prng_successor(data->nt0, 64);
  uint32_t p64b = prng_successor(data->nt1, 64);

  ks2 = data->ar0_enc ^ p64;

  s = lfsr_recovery32(data->ar0_enc ^ p64, 0);
  if (!s) return UINT64_MAX;

  for (t = s; (t->odd | t->even) && !recovery_is_cancelled(); ++t)
  {
    lfsr_rollback_word(t, 0, 0);
    lfsr_rollback_word(t, data->nr0_enc, 1);
    lfsr_rollback_word(t, data->uid ^ data->nt0, 0);
    crypto1_get_lfsr(t, &key);

    crypto1_word(t, data->uid ^ data->nt1, 0);
    crypto1_word(t, data->nr1_enc, 1);
    if (data->ar1_enc == (crypto1_word(t, 0, 0) ^ p64b))
    {
      free(s);
      return key;
    }
  }

  free(s);
  return UINT64_MAX;
}

FFI_PLUGIN_EXPORT uint64_t mfkey64(Mfkey64 *data)
{
  struct Crypto1State *revstate;
  uint64_t key;
  uint32_t p64 = prng_successor(data->nt, 64);
  uint32_t ks2 = data->ar_enc ^ p64;
  uint32_t ks3 = data->at_enc ^ prng_successor(p64, 32);

  revstate = lfsr_recovery64(ks2, ks3);
  if (revstate == NULL)
  {
    return UINT64_MAX;
  }

  lfsr_rollback_word(revstate, 0, 0);
  lfsr_rollback_word(revstate, 0, 0);
  lfsr_rollback_word(revstate, data->nr_enc, 1);
  lfsr_rollback_word(revstate, data->uid ^ data->nt, 0);
  crypto1_get_lfsr(revstate, &key);
  crypto1_destroy(revstate);

  return key;
}
