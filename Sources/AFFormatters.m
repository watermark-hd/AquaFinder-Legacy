// AFFormatters.m

#import "AFFormatters.h"

NSString *AFFormatByteCount(unsigned long long bytes)
{
    // NSByteCountFormatter は 10.8 からなので自前で作る
    if (bytes == 0) {
        return AFLocalized(@"Zero KB");
    }
    if (bytes < 1000ULL) {
        return [NSString stringWithFormat:AFLocalized(@"%llu bytes"), bytes];
    }
    double value = (double)bytes;
    if (bytes < 1000ULL * 1000ULL) {
        return [NSString stringWithFormat:@"%.0f KB", value / 1000.0];
    }
    if (bytes < 1000ULL * 1000ULL * 1000ULL) {
        return [NSString stringWithFormat:@"%.1f MB", value / (1000.0 * 1000.0)];
    }
    if (bytes < 1000ULL * 1000ULL * 1000ULL * 1000ULL) {
        return [NSString stringWithFormat:@"%.2f GB", value / (1000.0 * 1000.0 * 1000.0)];
    }
    return [NSString stringWithFormat:@"%.2f TB", value / (1000.0 * 1000.0 * 1000.0 * 1000.0)];
}

NSString *AFFormatDate(NSDate *date)
{
    static NSDateFormatter *formatter = nil;
    if (date == nil) {
        return @"--";
    }
    if (formatter == nil) {
        // Tiger の NSDateFormatter は、明示しないと古い(10.0)方式で動く
        formatter = [[NSDateFormatter alloc] init];
        [formatter setFormatterBehavior:NSDateFormatterBehavior10_4];
        [formatter setDateStyle:NSDateFormatterMediumStyle];
        [formatter setTimeStyle:NSDateFormatterShortStyle];
    }
    return [formatter stringFromDate:date];
}
