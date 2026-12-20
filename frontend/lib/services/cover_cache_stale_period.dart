/// The library's own cleanup drops index rows unused for this long, but
/// leaves their files on disk where the size and Clear cannot see them. So
/// it is set out of reach: [CoverDiskCache] alone removes pictures.
const Duration coverCacheStalePeriod = Duration(days: 36500);
