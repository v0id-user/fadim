#import "FDTest.h"

typedef struct {
	const char *name;
	FDTestFunction function;
} FDTestCase;

static FDTestCase gTests[512];
static int gTestCount;
static int gFailures;
static const char *gCurrent;

void FDTestRegister(const char *name, FDTestFunction function)
{
	if (gTestCount < (int)(sizeof(gTests) / sizeof(gTests[0]))) {
		gTests[gTestCount++] = (FDTestCase){name, function};
	}
}

void FDTestFail(const char *file, int line, NSString *message)
{
	gFailures++;
	const char *base = strrchr(file, '/');
	fprintf(stderr, "FAIL %s (%s:%d)\n      %s\n", gCurrent, base ? base + 1 : file, line, message.UTF8String);
}

int FDTestMain(int argc, const char *argv[])
{
	const char *filter = argc > 1 ? argv[1] : NULL;
	int ran = 0;
	for (int i = 0; i < gTestCount; i++) {
		if (filter && !strstr(gTests[i].name, filter)) continue;
		gCurrent = gTests[i].name;
		int before = gFailures;
		@autoreleasepool {
			gTests[i].function();
		}
		ran++;
		if (gFailures == before) printf("ok   %s\n", gTests[i].name);
	}
	printf("\n%d tests, %d failures\n", ran, gFailures);
	return gFailures ? 1 : 0;
}

int main(int argc, const char *argv[])
{
	@autoreleasepool {
		return FDTestMain(argc, argv);
	}
}
