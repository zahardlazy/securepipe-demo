// ECS deployment hook (PRE_SCALE_UP): nothing starts unless every image of the
// new revision was signed by the pipeline.  Any error also refuses.
import { readFileSync } from "node:fs";
import { ECRClient, GetAuthorizationTokenCommand } from "@aws-sdk/client-ecr";
import { ECSClient, DescribeServiceRevisionsCommand, DescribeTaskDefinitionCommand } from "@aws-sdk/client-ecs";
import { checkImage } from "./verify.mjs";

const publicKey = readFileSync(new URL("./cosign.pub", import.meta.url), "utf8");
const ecr = new ECRClient();
const ecs = new ECSClient();

export async function handler(event) {
  let image = "unknown image";
  try {
    const revision = event.executionDetails.targetServiceRevisionArn;
    const { serviceRevisions } = await ecs.send(new DescribeServiceRevisionsCommand({ serviceRevisionArns: [revision] }));
    // the revision itself lists its images only after a task has started, so read the task definition
    const { taskDefinition } = await ecs.send(new DescribeTaskDefinitionCommand({ taskDefinition: serviceRevisions[0].taskDefinition }));
    const images = taskDefinition.containerDefinitions.map((c) => c.image);
    if (!images.length) throw new Error("the revision lists no image");
    const { authorizationData } = await ecr.send(new GetAuthorizationTokenCommand());
    for (image of images) {
      if (!image.startsWith(`${process.env.REPOSITORY}@`)) throw new Error("not from the project repository");
      const reason = await checkImage(image, `Basic ${authorizationData[0].authorizationToken}`, publicKey);
      if (reason) throw new Error(reason);
      console.log(`ALLOW ${image}: signature, SBOM, provenance and scan summary are valid`);
    }
    return { hookStatus: "SUCCEEDED" };
  } catch (error) {
    console.log(`DENY ${image}: ${error.message}`);
    return { hookStatus: "FAILED" };
  }
}
