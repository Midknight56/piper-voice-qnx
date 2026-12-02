#include <stdio.h>
#include <stdlib.h>
#include <onnxruntime_c_api.h>

static void check(const OrtApi *api, OrtStatus *status)
{
    if (status != NULL) {
        fprintf(stderr, "%s\n", api->GetErrorMessage(status));
        api->ReleaseStatus(status);
        exit(EXIT_FAILURE);
    }
}

int main(void)
{
    const OrtApiBase *base = OrtGetApiBase();
    const OrtApi *api = base->GetApi(ORT_API_VERSION);
    if (api == NULL) {
        fputs("The library did not provide the header API version.\n", stderr);
        return EXIT_FAILURE;
    }

    OrtEnv *env = NULL;
    OrtSessionOptions *options = NULL;
    check(api, api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "ort_probe", &env));
    check(api, api->CreateSessionOptions(&options));

    printf("ORT_API_VERSION=%d\n", ORT_API_VERSION);
    printf("runtime_version=%s\n", base->GetVersionString());
    puts("environment_and_session_options=ok");
    api->ReleaseSessionOptions(options);
    api->ReleaseEnv(env);
    return EXIT_SUCCESS;
}
