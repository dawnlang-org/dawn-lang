cuda_tile.module @m {
  entry @fp8_fa_g6_longk_hopper14_f32(%arg0: tile<ptr<f8E4M3FN>>, %arg1: tile<ptr<f8E4M3FN>>, %arg2: tile<ptr<f8E4M3FN>>, %arg3: tile<ptr<f32>>, %arg4: tile<ptr<f32>>, %arg5: tile<i32>) optimization_hints=<sm_90 = {occupancy = 2}> {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg0 : tile<ptr<f8E4M3FN>>
    %3 = make_tensor_view %2, shape = [2, 64, 64], strides = [4096, 64, 1] : tensor_view<2x64x64xf8E4M3FN, strides=[4096, 64, 1]>
    %4 = make_partition_view %3 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<2x64x64xf8E4M3FN, strides=[4096, 64, 1]>, dim_map=[0, 1, 2]>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8, %9, %10 = get_tile_block_id : tile<i32>
    %11, %12, %13 = get_tile_block_id : tile<i32>
    %14, %15 = load_view_tko weak %4[%7, %8, %12] token=%0 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<2x64x64xf8E4M3FN, strides=[4096, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x64x64xf8E4M3FN>, token
    %16 = reshape %14 : tile<1x64x64xf8E4M3FN> -> tile<64x64xf8E4M3FN>
    %17 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %18 = offset %17, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %19 = make_tensor_view %18, shape = [2, 2], strides = [2, 1] : tensor_view<2x2xf32, strides=[2, 1]>
    %20 = make_partition_view %19 : partition_view<tile=(1x1), padding_value = zero, tensor_view<2x2xf32, strides=[2, 1]>, dim_map=[0, 1]>
    %21, %22, %23 = get_tile_block_id : tile<i32>
    %24, %25 = load_view_tko weak %20[%23, %1] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<2x2xf32, strides=[2, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xf32>, token
    %26 = reshape %24 : tile<1x1xf32> -> tile<f32>
    %27 = constant <i32: 1> : tile<i32>
    %28, %29 = load_view_tko weak %20[%23, %27] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<2x2xf32, strides=[2, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xf32>, token
    %30 = reshape %28 : tile<1x1xf32> -> tile<f32>
    %31 = constant <f32: 1.4426950216293335> : tile<f32>
    %32 = mulf %26, %31 rounding<nearest_even> : tile<f32>
    %33 = constant <f32: 0.00390625> : tile<f32>
    %34 = mulf %30, %33 rounding<nearest_even> : tile<f32>
    %35 = assume div_by<16>, %arg1 : tile<ptr<f8E4M3FN>>
    %36 = make_tensor_view %35, shape = [2, %arg5, 64], strides = [131072, 64, 1] : tile<i32> -> tensor_view<2x?x64xf8E4M3FN, strides=[131072, 64, 1]>
    %37 = make_partition_view %36 : partition_view<tile=(1x128x64), padding_value = zero, tensor_view<2x?x64xf8E4M3FN, strides=[131072, 64, 1]>, dim_map=[0, 1, 2]>
    %38 = assume div_by<16>, %arg2 : tile<ptr<f8E4M3FN>>
    %39 = make_tensor_view %38, shape = [2, %arg5, 64], strides = [131072, 64, 1] : tile<i32> -> tensor_view<2x?x64xf8E4M3FN, strides=[131072, 64, 1]>
    %40 = make_partition_view %39 : partition_view<tile=(1x128x64), padding_value = zero, tensor_view<2x?x64xf8E4M3FN, strides=[131072, 64, 1]>, dim_map=[0, 1, 2]>
    %41, %42, %43 = get_index_space_shape %37 : partition_view<tile=(1x128x64), padding_value = zero, tensor_view<2x?x64xf8E4M3FN, strides=[131072, 64, 1]>, dim_map=[0, 1, 2]> -> tile<i32>
    %44 = constant <i32: 1> : tile<i32>
    %45 = subi %arg5, %44 : tile<i32>
    %46 = constant <f32: 0.0> : tile<64x128xf32>
    %47 = constant <f32: 0.0> : tile<64x64xf32>
    %48 = constant <f32: -Infinity> : tile<64x1xf32>
    %49 = constant <f32: 0.0> : tile<64x1xf32>
    %50 = constant <i32: 1> : tile<i32>
    %51, %52, %53 = for %54 in (%1 to %42, step %50) : tile<i32> iter_values(%55 = %48, %56 = %49, %57 = %47) -> (tile<64x1xf32>, tile<64x1xf32>, tile<64x64xf32>) {
      %58, %59 = load_view_tko weak %37[%7, %54, %12] token=%0 : partition_view<tile=(1x128x64), padding_value = zero, tensor_view<2x?x64xf8E4M3FN, strides=[131072, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x128x64xf8E4M3FN>, token
      %60 = reshape %58 : tile<1x128x64xf8E4M3FN> -> tile<128x64xf8E4M3FN>
      %61 = permute %60 [1, 0] : tile<128x64xf8E4M3FN> -> tile<64x128xf8E4M3FN>
      %62 = mmaf %16, %61, %46 : tile<64x64xf8E4M3FN>, tile<64x128xf8E4M3FN>, tile<64x128xf32>
      %63 = reshape %32 : tile<f32> -> tile<1x1xf32>
      %64 = broadcast %63 : tile<1x1xf32> -> tile<64x128xf32>
      %65 = mulf %62, %64 rounding<nearest_even> : tile<64x128xf32>
      %66 = constant <i32: 128> : tile<i32>
      %67 = muli %54, %66 : tile<i32>
      %68 = reshape %67 : tile<i32> -> tile<1x1xi32>
      %69 = broadcast %68 : tile<1x1xi32> -> tile<64x128xi32>
      %70 = iota : tile<64xi32>
      %71 = reshape %70 : tile<64xi32> -> tile<64x1xi32>
      %72 = broadcast %71 : tile<64x1xi32> -> tile<64x128xi32>
      %73 = constant <i32: 0> : tile<64x128xi32>
      %74 = muli %72, %73 : tile<64x128xi32>
      %75 = addi %69, %74 : tile<64x128xi32>
      %76 = iota : tile<128xi32>
      %77 = reshape %76 : tile<128xi32> -> tile<1x128xi32>
      %78 = broadcast %77 : tile<1x128xi32> -> tile<64x128xi32>
      %79 = addi %75, %78 : tile<64x128xi32>
      %80 = reshape %45 : tile<i32> -> tile<1x1xi32>
      %81 = broadcast %80 : tile<1x1xi32> -> tile<64x128xi32>
      %82 = cmpi less_than_or_equal %79, %81, signed : tile<64x128xi32> -> tile<64x128xi1>
      %83 = constant <f32: -Infinity> : tile<64x128xf32>
      %84 = select %82, %65, %83 : tile<64x128xi1>, tile<64x128xf32>
      %85 = reduce %84 dim=1 identities=[-Infinity : f32] : tile<64x128xf32> -> tile<64xf32> (%86: tile<f32>, %87: tile<f32>) {
        %88 = maxf %86, %87 : tile<f32>
        yield %88 : tile<f32>
      }
      %89 = reshape %85 : tile<64xf32> -> tile<64x1xf32>
      %90 = maxf %55, %89 : tile<64x1xf32>
      %91 = broadcast %90 : tile<64x1xf32> -> tile<64x128xf32>
      %92 = subf %84, %91 rounding<nearest_even> : tile<64x128xf32>
      %93 = exp2 %92 flush_to_zero : tile<64x128xf32>
      %94 = subf %55, %90 rounding<nearest_even> : tile<64x1xf32>
      %95 = exp2 %94 flush_to_zero : tile<64x1xf32>
      %96 = reduce %93 dim=1 identities=[0.0 : f32] : tile<64x128xf32> -> tile<64xf32> (%97: tile<f32>, %98: tile<f32>) {
        %99 = addf %97, %98 rounding<nearest_even> : tile<f32>
        yield %99 : tile<f32>
      }
      %100 = reshape %96 : tile<64xf32> -> tile<64x1xf32>
      %101 = mulf %56, %95 rounding<nearest_even> : tile<64x1xf32>
      %102 = addf %101, %100 rounding<nearest_even> : tile<64x1xf32>
      %103 = constant <f32: 256.0> : tile<64x128xf32>
      %104 = mulf %93, %103 rounding<nearest_even> : tile<64x128xf32>
      %105 = ftof %104 rounding<nearest_even> : tile<64x128xf32> -> tile<64x128xf8E4M3FN>
      %106, %107 = load_view_tko weak %40[%7, %54, %12] token=%0 : partition_view<tile=(1x128x64), padding_value = zero, tensor_view<2x?x64xf8E4M3FN, strides=[131072, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x128x64xf8E4M3FN>, token
      %108 = reshape %106 : tile<1x128x64xf8E4M3FN> -> tile<128x64xf8E4M3FN>
      %109 = mmaf %105, %108, %47 : tile<64x128xf8E4M3FN>, tile<128x64xf8E4M3FN>, tile<64x64xf32>
      %110 = broadcast %95 : tile<64x1xf32> -> tile<64x64xf32>
      %111 = mulf %57, %110 rounding<nearest_even> : tile<64x64xf32>
      %112 = addf %111, %109 rounding<nearest_even> : tile<64x64xf32>
      continue %90, %102, %112 : tile<64x1xf32>, tile<64x1xf32>, tile<64x64xf32>
    }
    %113 = broadcast %52 : tile<64x1xf32> -> tile<64x64xf32>
    %114 = divf %53, %113 rounding<approx> flush_to_zero : tile<64x64xf32>
    %115 = reshape %34 : tile<f32> -> tile<1x1xf32>
    %116 = broadcast %115 : tile<1x1xf32> -> tile<64x64xf32>
    %117 = mulf %114, %116 rounding<nearest_even> : tile<64x64xf32>
    %118 = reshape %117 : tile<64x64xf32> -> tile<1x64x64xf32>
    %119 = assume div_by<16>, %arg3 : tile<ptr<f32>>
    %120 = make_tensor_view %119, shape = [2, 64, 64], strides = [4096, 64, 1] : tensor_view<2x64x64xf32, strides=[4096, 64, 1]>
    %121 = make_partition_view %120 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<2x64x64xf32, strides=[4096, 64, 1]>, dim_map=[0, 1, 2]>
    %122 = store_view_tko weak %118, %121[%7, %8, %12] token=%0 : tile<1x64x64xf32>, partition_view<tile=(1x64x64), padding_value = zero, tensor_view<2x64x64xf32, strides=[4096, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
