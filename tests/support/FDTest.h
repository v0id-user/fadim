/*
 * A minimal test harness. The Command Line Tools ship without XCTest, so Fadim's unit tests use
 * this instead: each FD_TEST registers a function, and FDTestMain runs them all and reports.
 */

#import <Foundation/Foundation.h>

typedef void (*FDTestFunction)(void);

void FDTestRegister(const char *name, FDTestFunction function);
void FDTestFail(const char *file, int line, NSString *message);
int FDTestMain(int argc, const char *argv[]);

#define FD_TEST(name) \
	static void name(void); \
	__attribute__((constructor)) static void name##_register(void) { FDTestRegister(#name, name); } \
	static void name(void)

#define FDExpect(condition) do { \
	if (!(condition)) FDTestFail(__FILE__, __LINE__, @"expected: " @#condition); \
} while (0)

#define FDExpectEqualObjects(actual, expected) do { \
	id _a = (actual); id _e = (expected); \
	if (!((_a == nil && _e == nil) || [_a isEqual:_e])) \
		FDTestFail(__FILE__, __LINE__, [NSString stringWithFormat:@"%s\n      got:      %@\n      expected: %@", #actual, _a, _e]); \
} while (0)

#define FDExpectEqual(actual, expected) do { \
	long long _a = (long long)(actual); long long _e = (long long)(expected); \
	if (_a != _e) FDTestFail(__FILE__, __LINE__, [NSString stringWithFormat:@"%s: got %lld, expected %lld", #actual, _a, _e]); \
} while (0)
